# Shared setup for the template test suite (bats). Renders the
# .chezmoitemplates/*.tmpl files through chezmoi — the templates are plain
# bash, but rendering them through chezmoi keeps the source of truth — and
# makes the repo root available as $REPO_ROOT.

REPO_ROOT="$(cd "$(dirname "${BATS_TEST_FILENAME}")/../.." && pwd)"
export REPO_ROOT

# render_template <template-name> <output-file>
render_template() {
  (cd "$REPO_ROOT" && chezmoi execute-template "{{ template \"$1\" . }}") > "$2"
}