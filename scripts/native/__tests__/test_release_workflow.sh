#!/usr/bin/env bash
set -euo pipefail

workflow="$(dirname "$0")/../../../.github/workflows/release.yml"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
ruby -ryaml - "$workflow" "$(dirname "$workflow")/ci.yml" <<'RUBY'
jobs = YAML.load_file(ARGV.fetch(0)).fetch("jobs")
release = jobs.fetch("release")
abort "release must wait for Qt tests" unless release.fetch("needs").include?("qt-tests")
abort "release must require successful dependencies" unless release.fetch("if") == "inputs.preview_only != true"

gate = jobs.fetch("qt-tests")
abort "expected the shared Qt workflow" unless gate.fetch("uses") == "./.github/workflows/ci.yml" && gate.dig("with", "qt_only") == true
abort "unexpected Qt test trigger" unless gate.fetch("needs") == "version" &&
  gate.fetch("if") == "needs.version.outputs.build == 'true' && inputs.preview_only != true"

qt = YAML.load_file(ARGV.fetch(1)).fetch("jobs").fetch("qt")
platforms = qt.fetch("strategy").fetch("matrix").fetch("os")
%w[windows ubuntu].each do |platform|
  abort "missing Qt tests on #{platform}" unless platforms.any? { |os| os.start_with?("#{platform}-") }
end
abort "missing ctest step" unless qt.fetch("steps").any? { |step| step["run"].to_s.start_with?("ctest ") }
[qt, jobs.fetch("package")].each do |job|
  checkout = job.fetch("steps").find { |step| step["uses"].to_s.start_with?("actions/checkout@") }
  abort "expected checkout of the triggering SHA" unless checkout && [nil, '${{ github.sha }}'].include?(checkout.dig("with", "ref"))
end
RUBY
ruby -ryaml -e '
  steps = YAML.load_file(ARGV.fetch(0)).fetch("jobs").fetch("release").fetch("steps")
  puts steps.find { |step| step["name"] == "Create or update the release" }.fetch("run")
' "$workflow" > "$tmp/release.sh"
bash -n "$tmp/release.sh"

cd "$tmp"
mkdir bin assets
touch CHANGELOG.md assets/package.zip
echo '{"version":"1.2.3"}' > package.json
cat > bin/gh <<'MOCK'
#!/usr/bin/env bash
echo "$*" >> calls
if [[ "$1 $2" == "release view" ]]; then
  case "$RELEASE_STATE" in
    public) echo false ;;
    draft) echo true ;;
    missing) exit 1 ;;
  esac
fi
MOCK
chmod +x bin/gh
export PATH="$PWD/bin:$PATH" GITHUB_SHA=abc123 MACOS_MODE=distribution WINDOWS_SIGNATURE=Valid

check_release() {
  local state="$1" branch="$2"
  shift 2
  : > calls
  RELEASE_STATE="$state" GITHUB_REF="refs/heads/$branch" bash -e release.sh > output
  printf '%s\n' "release view v1.2.3 --json isDraft --jq .isDraft" "$@" > expected
  diff -u expected calls
  if [[ "$state" == public ]]; then
    grep -Ei '^::notice::.*v1\.2\.3.*public.*artifacts.*(bump|increase).*version' output
  fi
  echo "PASS $state on $branch"
}

check_release public develop
check_release public topic
upload="release upload v1.2.3 assets/package.zip --clobber"
edit="release edit v1.2.3 --notes-file notes.md"
check_release draft develop "$upload" "$edit --draft=false --target $GITHUB_SHA"
check_release draft topic "$upload" "$edit"
create="release create v1.2.3 assets/package.zip"
options="--target $GITHUB_SHA --title Viezan v1.2.3 --notes-file notes.md"
check_release missing develop "$create $options"
check_release missing topic "$create --draft $options"
