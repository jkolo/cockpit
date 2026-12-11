#!/bin/sh
# Installs cockpit from this fork's `integration` branch, every part of it: the Claude Code plugin and the Herdr app mod
# (through the `cockpit` marketplace, pointed at the fork's integration branch) and the cockpit binary (built here).
# Run it instead of `cockpit update`; a plain `cockpit update` afterwards keeps the plugin and the mod but brings the
# release's binary back.
#
#   sh scripts/install-integration.sh            integration on upstream/main with every fix/* and local/* branch,
#                                                pushed, then installed
#   sh scripts/install-integration.sh --switch   once: points the `cockpit` marketplace at the fork (it is removed and
#                                                added again, which uninstalls and reinstalls the plugin; cockpit keeps
#                                                no plugin options or data, its config is ~/.config/cockpit)
set -eu

fork=${COCKPIT_FORK:-jkolo/cockpit}
branch=integration
manifest=plugin/.claude-plugin/plugin.json
switch=
for arg in "$@"; do
  case "$arg" in
    --switch) switch=1 ;;
    *) echo "usage: sh scripts/install-integration.sh [--switch]" >&2 && exit 2 ;;
  esac
done
PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$HOME/.local/bin:$PATH"
repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"
say() { printf '\n== %s\n' "$*"; }

[ "$(git branch --show-current)" = "$branch" ] || { echo "check out $branch first (git switch $branch)" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "the working tree has changes: commit or stash them first" >&2; exit 1; }

say "integration on upstream/main"
git fetch -q upstream
if ! git merge -q --no-edit upstream/main; then
  # The one conflict to expect: the plugin's version, which integration stamps with a fourth number.
  if [ "$(git diff --name-only --diff-filter=U)" = "$manifest" ]; then
    git checkout -q --theirs "$manifest" && git add "$manifest" && git commit -q --no-edit
  else
    echo "merge conflicts: resolve them, commit, and run this again" >&2
    exit 1
  fi
fi
for b in $(git for-each-ref --format='%(refname:short)' refs/heads/fix/ refs/heads/local/); do
  git merge-base --is-ancestor "$b" HEAD || { echo "merging $b"; git merge -q --no-ff --no-edit "$b"; }
done

# Claude Code updates a plugin when its version changes: integration's is upstream's and a fourth number, raised
# whenever integration changed since the last stamp. cockpit compares versions number by number, so 1.10.4.2 is no
# older than the 1.10.4 release, and 1.10.5 is newer.
upstream_version=$(git show upstream/main:"$manifest" | jq -r .version)
current=$(jq -r .version "$manifest")
stamp=$(git log -1 --format=%H --grep='^chore(local): integration ' || true)
if [ -z "$stamp" ] || ! git diff --quiet "$stamp" HEAD -- . ":(exclude)$manifest" || [ "${current%.*}" != "$upstream_version" ]; then
  case "$current" in
    "$upstream_version".*) n=$((${current##*.} + 1)) ;;
    *) n=1 ;;
  esac
  version="$upstream_version.$n"
  jq --arg v "$version" '.version = $v' "$manifest" > "$manifest.tmp" && mv "$manifest.tmp" "$manifest"
  git add "$manifest" && git commit -q -m "chore(local): integration $version"
fi
version=$(jq -r .version "$manifest")
echo "integration is $version ($(git rev-parse --short HEAD))"

say "push to $fork"
git push -q origin "$branch"

say "the cockpit marketplace"
# However Claude Code writes the source down, it names the fork and the branch.
source=$(jq -c '.cockpit.source // empty' "$HOME/.claude/plugins/known_marketplaces.json" 2>/dev/null || echo "")
case "$source" in
  *"$fork"*"\"$branch\""* | *"$fork#$branch"* | *"$fork.git#$branch"*) on_fork=1 ;;
  *) on_fork= ;;
esac
if [ -z "$on_fork" ]; then
  if [ -z "$switch" ]; then
    echo "the cockpit marketplace comes from ${source:-nowhere} — run with --switch once to point it at $fork#$branch" >&2
    exit 1
  fi
  claude plugin marketplace remove cockpit
  claude plugin marketplace add "$fork#$branch"
  claude plugin install cockpit@cockpit
fi

say "the cockpit binary"
(cd herdr/tui && cargo build -q --release -p cockpit-cli)
built="$repo/herdr/tui/target/release/cockpit"

say "update: plugin, mod, hub"
root=$(readlink -f "$HOME/.config/cockpit/herdr")
sh "$root/update.sh"
# update.sh fetched the release's binary: integration's takes its place, and the hub restarts on it.
root=$(readlink -f "$HOME/.config/cockpit/herdr")
install -m 755 "$built" "$root/bin/cockpit"
"$root/bin/cockpit" hub stop >/dev/null 2>&1 || true
"$root/bin/cockpit" hub start >/dev/null
# update.sh put the Herdr app's layout, mod and keys in place with the release's binary: integration's does it again,
# so what integration changed in them (the PC keymap, say) reaches the window.
app_home=${HERDR_APP_HOME:-$HOME/.config/herdr-app}
[ -f "$app_home/layouts/cockpit.json" ] && "$root/bin/cockpit" app install

say "done"
echo "plugin $(jq -r .version "$root/../plugin/.claude-plugin/plugin.json"), $("$root/bin/cockpit" --version) built from integration $(git rev-parse --short HEAD)"
echo "busy Claude sessions pick the plugin up with /reload-plugins (update.sh reloaded the idle ones)"
