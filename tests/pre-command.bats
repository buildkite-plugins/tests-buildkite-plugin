#!/usr/bin/env bats

setup() {
  load "$BATS_PLUGIN_PATH/load.bash"

  # Uncomment to debug the relevant stubbed commands
  # export BUILDKITE_AGENT_STUB_DEBUG=/dev/tty
  # export CURL_STUB_DEBUG=/dev/tty
  # export MKTEMP_STUB_DEBUG=/dev/tty
}

@test "sets env vars using a two-hour OIDC token by default" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg" 
  export BUILDKITE_PIPELINE_SLUG="mypipeline" 

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"

  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200"

  export BUILDKITE_PLUGIN_TESTS_INSTALL_CLIENT=false

  run $PWD/hooks/pre-command
  assert_success

  source ${BUILDKITE_ENV_FILE}
  assert_equal "${BUILDKITE_TEST_ENGINE_SUITE_SLUG}" mypipeline
  assert_equal "${BUILDKITE_ANALYTICS_TOKEN}" faketoken
  assert_equal "${BUILDKITE_TEST_ENGINE_API_ACCESS_TOKEN}" faketoken

  unstub buildkite-agent
  unstub curl
}

@test "overrides the suite token lifetime without extending the bootstrap token" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"
  export BUILDKITE_PLUGIN_TESTS_INSTALL_CLIENT=false
  export BUILDKITE_PLUGIN_TESTS_OIDC_LIFETIME=900

  suite_audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"
  org_audience="https://buildkite.com/myorg"

  stub buildkite-agent \
    "oidc request-token --audience ${suite_audience} --lifetime 900 : echo suitetoken" \
    "oidc request-token --audience ${org_audience} --lifetime 300 : echo orgtoken"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer suitetoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 401" \
    "-s -w '\\n%{http_code}' -X POST -H 'Authorization: Bearer orgtoken' -H 'Content-Type: application/json' --data '{}' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/create_from_pipeline' : echo '{}' ; echo 201"

  run $PWD/hooks/pre-command
  assert_success

  source "${BUILDKITE_ENV_FILE}"
  assert_equal "${BUILDKITE_TEST_ENGINE_SUITE_SLUG}" mypipeline
  assert_equal "${BUILDKITE_ANALYTICS_TOKEN}" suitetoken
  assert_equal "${BUILDKITE_TEST_ENGINE_API_ACCESS_TOKEN}" suitetoken

  run cat "${BUILDKITE_ENV_FILE}"
  refute_output --partial orgtoken

  unstub buildkite-agent
  unstub curl
}

@test "fails when pinned bktec version is too old for upload_results" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_VERSION=2.6.0
  export BUILDKITE_TEST_ENGINE_UPLOAD_RESULTS=true

  run $PWD/hooks/pre-command
  assert_failure
  assert_output --partial "Error: bktec 2.6.0 does not support upload_results"
}

@test "does not fail when pinned bktec version is too old but upload_results is disabled" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_VERSION=2.6.0
  export BUILDKITE_TEST_ENGINE_UPLOAD_RESULTS=false

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"
  tmpdir="/tmp/buildkite-plugin-test-engine/2.6.0/linux_amd64"
  tmpfile="${tmpdir}/bktec.1234567"

  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub mktemp "${tmpdir}/bktec.XXXXXXX : echo ${tmpfile}"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200" \
    "-fL --retry 3 --progress-bar https://github.com/buildkite/test-engine-client/releases/download/v2.6.0/bktec_2.6.0_linux_amd64 -o ${tmpfile} : cp $PWD/tests/fixtures/bktec_2.6.0 ${tmpfile}" \
    "-sfL https://github.com/buildkite/test-engine-client/releases/download/v2.6.0/bktec_2.6.0_checksums.txt : cat $PWD/tests/fixtures/bktec_2.6.0_checksums.txt"
  export BUILDKITE_PLUGIN_TESTS_INSTALL_CLIENT=true

  run $PWD/hooks/pre-command
  assert_success
  refute_output --partial "Error: bktec 2.6.0 does not support upload_results"
}

@test "warns when existing bktec on PATH is too old for upload_results" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"
  export BUILDKITE_TEST_ENGINE_UPLOAD_RESULTS=true

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"

  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200"
  stub bktec \
    "--version : echo 'bktec version 2.6.0'"

  run bash -c '
    original_path="$PATH"
    source "$1"
    [[ "$PATH" == "$original_path" &&
       "$BUILDKITE_TEST_ENGINE_CLIENT_PATH" == "$(command -v bktec)" &&
       ! -e "${BUILDKITE_TEST_ENGINE_CLIENT_PATH%/*}/bktest" ]]
  ' bash "$PWD/hooks/pre-command"
  assert_success
  assert_output --partial "Warning: bktec 2.6.0 does not support upload_results"

  unstub bktec
}

@test "continues with a warning when get_suite returns an unexpected status" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"

  stub buildkite-agent \
    "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 500"

  export BUILDKITE_PLUGIN_TESTS_INSTALL_CLIENT=false

  run $PWD/hooks/pre-command
  assert_success
  assert_output --partial "Warning: could not confirm Test Suite exists"
}

@test "continues with a warning when create_suite returns an unexpected status" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"

  suite_audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"
  org_audience="https://buildkite.com/myorg"

  stub buildkite-agent \
    "oidc request-token --audience ${suite_audience} --lifetime 7200 : echo suitetoken" \
    "oidc request-token --audience ${org_audience} --lifetime 300 : echo orgtoken"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer suitetoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 404" \
    "-s -w '\\n%{http_code}' -X POST -H 'Authorization: Bearer orgtoken' -H 'Content-Type: application/json' --data '{}' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/create_from_pipeline' : echo '{}' ; echo 500"

  export BUILDKITE_PLUGIN_TESTS_INSTALL_CLIENT=false

  run $PWD/hooks/pre-command
  assert_success
  assert_output --partial "Warning: could not create Test Suite"

  unstub buildkite-agent
  unstub curl
}

@test "downloads a pinned bktec prerelease" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_VERSION="v3.1.0-rc.1"

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"
  tmpdir="/tmp/buildkite-plugin-test-engine/3.1.0-rc.1/linux_amd64"
  tmpfile="${tmpdir}/bktec.1234567"

  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub mktemp "${tmpdir}/bktec.XXXXXXX : echo ${tmpfile}"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200" \
    "-fL --retry 3 --progress-bar https://github.com/buildkite/test-engine-client/releases/download/v3.1.0-rc.1/bktec_3.1.0-rc.1_linux_amd64 -o ${tmpfile} : cp $PWD/tests/fixtures/bktec_2.6.0 ${tmpfile}" \
    "-sfL https://github.com/buildkite/test-engine-client/releases/download/v3.1.0-rc.1/bktec_3.1.0-rc.1_checksums.txt : cat $PWD/tests/fixtures/bktec_3.1.0-rc.1_checksums.txt"
  export BUILDKITE_PLUGIN_TESTS_INSTALL_CLIENT=true

  source $PWD/hooks/pre-command

  assert_equal "${BUILDKITE_TEST_ENGINE_CLIENT_PATH}" /tmp/buildkite-plugin-test-engine/3.1.0-rc.1/linux_amd64/bktec

  run "${BUILDKITE_TEST_ENGINE_CLIENT_PATH}"
  assert_output "fake bktec"
}

@test "uses legacy Latest to download and verify the canonical CLI release" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg" 
  export BUILDKITE_PIPELINE_SLUG="mypipeline" 
  export TMPDIR="${BATS_TEST_TMPDIR}"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_OS="linux"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_ARCH="amd64"

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"
  tmpdir="${TMPDIR}/buildkite-plugin-test-engine/3.6.0/linux_amd64"
  tmpfile="${tmpdir}/bktest.1234567"

  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub mktemp "${tmpdir}/bktest.XXXXXXX : echo ${tmpfile}"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200" \
    "-sf https://api.github.com/repos/buildkite/test-engine-client/releases/latest : echo '{\"tag_name\":\"v3.6.0\"}'" \
    "-fL --retry 3 --progress-bar https://github.com/buildkite/bktest/releases/download/v3.6.0/bktest_3.6.0_linux_amd64 -o ${tmpfile} : cp $PWD/tests/fixtures/bktec_2.6.0 ${tmpfile}" \
    "-sfL https://github.com/buildkite/bktest/releases/download/v3.6.0/bktest_3.6.0_checksums.txt : cat $PWD/tests/fixtures/bktest_3.6.0_checksums.txt" \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200"
  export BUILDKITE_PLUGIN_TESTS_INSTALL_CLIENT=true

  source $PWD/hooks/pre-command

  assert_equal "${BUILDKITE_TEST_ENGINE_CLIENT_PATH}" "${tmpdir}/bktec"
  assert_equal "$(command -v bktec)" "${BUILDKITE_TEST_ENGINE_CLIENT_PATH}"
  assert_equal "$(readlink "${BUILDKITE_TEST_ENGINE_CLIENT_PATH}")" bktest
  assert_equal "$(command -v bktest)" "${tmpdir}/bktest"

  # Reuse the downloaded bktest when a later step requests the version explicitly.
  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_VERSION=v3.6.0
  source $PWD/hooks/pre-command

  run "${BUILDKITE_TEST_ENGINE_CLIENT_PATH}"
  assert_success
  assert_output "fake bktec"

  unstub buildkite-agent
  unstub mktemp
  unstub curl
}

@test "reuses a pre-migration cache entry for the pinned version" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_VERSION="3.6.0"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_OS="linux"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_ARCH="amd64"
  export TMPDIR="${BATS_TEST_TMPDIR}"
  # Older tester images share mock plans across tests; isolate this test's stubs.
  export BATS_MOCK_TMPDIR="${BATS_TEST_TMPDIR}"
  export BATS_MOCK_BINDIR="${BATS_MOCK_TMPDIR}/bin"
  export PATH="${BATS_MOCK_BINDIR}:${PATH}"

  old_dir="${BATS_TEST_TMPDIR}/old-bin"
  selected_dir="${TMPDIR}/buildkite-plugin-test-engine/3.6.0/linux_amd64"
  mkdir -p "$old_dir" "$selected_dir"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "bktec version 3.3.0"' > "${old_dir}/bktec"
  printf '%s\n' '#!/usr/bin/env bash' 'echo "bktest v3.6.0"' > "${selected_dir}/bktec"
  chmod +x "${old_dir}/bktec" "${selected_dir}/bktec"
  export PATH="${old_dir}:${PATH}"

  run bktec --version
  assert_success
  assert_output "bktec version 3.3.0"

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"
  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200"

  source "$PWD/hooks/pre-command"

  assert_equal "${BUILDKITE_TEST_ENGINE_CLIENT_PATH}" "${selected_dir}/bktec"
  run bktec --version
  assert_success
  assert_output "bktest v3.6.0"

  run bktest --version
  assert_success
  assert_output "bktest v3.6.0"

  unstub buildkite-agent
  unstub curl
}

@test "exports the tests printed by manual-selection-command" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"
  export BUILDKITE_PLUGIN_TESTS_INSTALL_CLIENT=false
  export BUILDKITE_PLUGIN_TESTS_MANUAL_SELECTION_COMMAND="printf 'spec/a_spec.rb\nspec/b_spec.rb\n'"

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"

  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200"

  source $PWD/hooks/pre-command 2>/dev/null

  assert_equal "${BUILDKITE_TEST_ENGINE_SELECTION_SELECTORS}" $'spec/a_spec.rb\nspec/b_spec.rb'
  run cat "${BUILDKITE_ENV_FILE}"
  refute_output --partial "BUILDKITE_TEST_ENGINE_SELECTION_SELECTORS"
}

@test "fails when manual-selection-command fails" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"
  export BUILDKITE_PLUGIN_TESTS_INSTALL_CLIENT=false
  export BUILDKITE_PLUGIN_TESTS_MANUAL_SELECTION_COMMAND="echo spec/a_spec.rb; exit 3"

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"

  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200"

  run $PWD/hooks/pre-command
  assert_failure
  assert_output --partial "Error: manual-selection-command failed with exit status 3"
}

@test "exports an empty selection when manual-selection-command prints no tests" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"
  export BUILDKITE_PLUGIN_TESTS_INSTALL_CLIENT=false
  export BUILDKITE_PLUGIN_TESTS_MANUAL_SELECTION_COMMAND="true"

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"

  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200"

  source $PWD/hooks/pre-command 2>"${BATS_TEST_TMPDIR}/stderr"

  assert_equal "${BUILDKITE_TEST_ENGINE_SELECTION_SELECTORS-unset}" ""
  run cat "${BATS_TEST_TMPDIR}/stderr"
  assert_output --partial "Selected 0 tests"
}

@test "skips manual-selection-command when selection-strategy is not manual" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"
  export BUILDKITE_PLUGIN_TESTS_INSTALL_CLIENT=false
  export BUILDKITE_PLUGIN_TESTS_SELECTION_STRATEGY="random"
  export BUILDKITE_PLUGIN_TESTS_MANUAL_SELECTION_COMMAND="echo ran > ${BATS_TEST_TMPDIR}/ran"
  # Too old for manual selection, which is skipped, so it mustn't fail.
  export BUILDKITE_PLUGIN_TESTS_CLIENT_VERSION=3.2.1
  unset BUILDKITE_TEST_ENGINE_SELECTION_SELECTORS

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"

  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200"

  source $PWD/hooks/pre-command 2>"${BATS_TEST_TMPDIR}/stderr"

  assert_equal "${BUILDKITE_TEST_ENGINE_SELECTION_SELECTORS-unset}" "unset"
  assert [ ! -e "${BATS_TEST_TMPDIR}/ran" ]
  run cat "${BATS_TEST_TMPDIR}/stderr"
  assert_output --partial "Warning: skipping manual-selection-command because selection-strategy is 'random', not manual"
}

@test "fails when pinned bktec version is too old for manual test selection" {
  export BUILDKITE_PLUGIN_TESTS_CLIENT_VERSION=3.2.1
  export BUILDKITE_PLUGIN_TESTS_MANUAL_SELECTION_COMMAND="echo spec/a_spec.rb"

  run $PWD/hooks/pre-command
  assert_failure
  assert_output --partial "Error: bktec 3.2.1 does not support manual test selection"
}

@test "warns when existing bktec on PATH is too old for manual test selection" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"
  export BUILDKITE_PLUGIN_TESTS_MANUAL_SELECTION_COMMAND="echo spec/a_spec.rb"

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"

  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200"
  stub bktec \
    "--version : echo 'bktec version 3.2.1'"

  run $PWD/hooks/pre-command
  assert_success
  assert_output --partial "Warning: bktec 3.2.1 does not support manual test selection"

  unstub bktec
}

@test "fails without installing bktest when the download fails its checksum" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_VERSION="3.6.0"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_OS="linux"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_ARCH="amd64"
  export TMPDIR="${BATS_TEST_TMPDIR}"

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"
  tmpdir="${TMPDIR}/buildkite-plugin-test-engine/3.6.0/linux_amd64"
  tmpfile="${tmpdir}/bktest.1234567"

  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub mktemp "${tmpdir}/bktest.XXXXXXX : touch ${tmpfile}; echo ${tmpfile}"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200" \
    "-fL --retry 3 --progress-bar https://github.com/buildkite/bktest/releases/download/v3.6.0/bktest_3.6.0_linux_amd64 -o ${tmpfile} : true" \
    "-sfL https://github.com/buildkite/bktest/releases/download/v3.6.0/bktest_3.6.0_checksums.txt : cat $PWD/tests/fixtures/bktest_3.6.0_checksums.txt"
  export BUILDKITE_PLUGIN_TESTS_INSTALL_CLIENT=true

  run $PWD/hooks/pre-command
  assert_failure
  assert_output --partial "Checksum mismatch for bktest_3.6.0_linux_amd64"
  assert [ ! -e "${tmpdir}/bktest" ]

  unstub buildkite-agent
  unstub mktemp
  unstub curl
}

@test "fails without installing bktest when the download fails and checksums are unavailable" {
  export BUILDKITE_ENV_FILE=$(mktemp)
  export BUILDKITE_ORGANIZATION_SLUG="myorg"
  export BUILDKITE_PIPELINE_SLUG="mypipeline"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_VERSION="3.6.0"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_OS="linux"
  export BUILDKITE_PLUGIN_TESTS_CLIENT_ARCH="amd64"
  export TMPDIR="${BATS_TEST_TMPDIR}"

  audience="https://buildkite.com/organizations/myorg/analytics/suites/mypipeline"
  tmpdir="${TMPDIR}/buildkite-plugin-test-engine/3.6.0/linux_amd64"
  tmpfile="${tmpdir}/bktest.1234567"

  stub buildkite-agent "oidc request-token --audience ${audience} --lifetime 7200 : echo faketoken"
  stub mktemp "${tmpdir}/bktest.XXXXXXX : touch ${tmpfile}; echo ${tmpfile}"
  stub curl \
    "-s -w '\\n%{http_code}' -H 'Authorization: Bearer faketoken' 'https://api.buildkite.com/v2/analytics/organizations/myorg/suites/mypipeline' : echo '{}' ; echo 200" \
    "-fL --retry 3 --progress-bar https://github.com/buildkite/bktest/releases/download/v3.6.0/bktest_3.6.0_linux_amd64 -o ${tmpfile} : exit 22" \
    "-sfL https://github.com/buildkite/bktest/releases/download/v3.6.0/bktest_3.6.0_checksums.txt : exit 22"
  export BUILDKITE_PLUGIN_TESTS_INSTALL_CLIENT=true

  run $PWD/hooks/pre-command
  assert_failure
  assert [ ! -e "${tmpdir}/bktest" ]

  unstub buildkite-agent
}
