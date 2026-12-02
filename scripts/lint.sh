#!/usr/bin/env bash
# Static checks for the whole repo (plan §11). Run with `make lint`; the CI runs the same.
# Each check prints ✔/✘; the script exits non-zero if any check fails.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
cd "$REPO_ROOT"

failed=0
pass() { printf '  \033[32m✔\033[0m %s\n' "$1"; }
fail() { printf '  \033[31m✘\033[0m %s\n' "$1"; failed=1; }

# Files tracked by Git or new and not ignored (so the check also covers uncommitted work).
repo_files() { git ls-files --cached --others --exclude-standard -- "$@" | sort -u; }

# --- 1. YAML parses ----------------------------------------------------------
# Helm templates (*/templates/*) contain Go templating and are checked by rendering (step 4).
yaml_ok=1
while IFS= read -r f; do
  [ -f "$f" ] || continue
  yq -e 'true' "$f" >/dev/null 2>&1 || { fail "invalid YAML: $f"; yaml_ok=0; }
done < <(repo_files '*.yaml' '*.yml' | grep -v '/templates/')
[ "$yaml_ok" = 1 ] && pass "YAML files parse"

# --- 2. Shell scripts ----------------------------------------------------------
# (no mapfile: macOS ships bash 3.2)
shell_files=()
while IFS= read -r f; do [ -f "$f" ] && shell_files+=("$f"); done \
  < <(repo_files 'scripts/*.sh' 'infra/*.sh' 'bootstrap/*.sh' '.githooks/*')
if [ ${#shell_files[@]} -eq 0 ] || shellcheck -x "${shell_files[@]}"; then
  pass "shellcheck (${#shell_files[@]} files)"
else
  fail "shellcheck"
fi

# --- 3. Pinned versions (CLAUDE.md: nothing floating) -------------------------
pin_ok=1
for env_dir in clusters/*/; do
  values="$env_dir/values.yaml"
  [ -f "$values" ] || continue
  # Every component that pulls from an external repo must pin a non-floating version.
  while IFS=$'\t' read -r name version; do
    case "$version" in
      ""|null|latest|HEAD|main|master|"*") fail "$values: component '$name' has no pinned version ('$version')"; pin_ok=0 ;;
    esac
  done < <(yq -r '.components | to_entries[] | select(.value.repo) | [.key, (.value.version // "")] | @tsv' "$values")
done
for infra in clusters/*/infra.yaml; do
  [ -f "$infra" ] || continue
  case "$(yq -r '.rke2.version // "none"' "$infra")" in
    ""|latest|stable|null) fail "$infra: floating RKE2 version"; pin_ok=0 ;;
  esac
done
# Floating image tags or revisions anywhere in the manifests we own.
if repo_files '*.yaml' '*.yml' | xargs -r grep -nE '(:latest\b|tag:\s*"?latest"?|targetRevision:\s*"?HEAD"?)' 2>/dev/null; then
  fail "floating tag/revision found (see lines above)"; pin_ok=0
fi
[ "$pin_ok" = 1 ] && pass "versions pinned"

# --- 4. Rendered manifests -----------------------------------------------------
# Extended task by task as components are added (apps/ chart, platform/*).
if [ -f scripts/render.sh ]; then
  rendered="$(mktemp "${TMPDIR:-/tmp}/kruzer-rendered.XXXXXX")"
  trap 'rm -f "$rendered"' EXIT
  "$REPO_ROOT/scripts/render.sh" > "$rendered" || fail "render.sh failed"

  # Every image that would run must have a fixed tag or digest, upstream charts included.
  # Text search (not yq) so images embedded in ConfigMaps (helper pods) are covered too.
  images="$(grep -oE 'image:[[:space:]]*"?[^"[:space:]{}]+' "$rendered" \
    | sed -E 's/^image:[[:space:]]*"?//' | grep -E '[a-z0-9]' | sort -u)"
  floating=""
  while IFS= read -r img; do
    [ -n "$img" ] || continue
    name="${img##*/}"   # last path segment: repo[:tag][@digest]
    case "$img" in
      *@sha256:*) ;;                                   # digest: pinned
      *:latest)   floating="$floating $img" ;;
      *)          [[ "$name" == *:* ]] || floating="$floating $img" ;;   # no tag
    esac
  done <<<"$images"
  if [ -n "$floating" ]; then
    fail "images without a pinned tag:$floating"
  else
    pass "rendered images pinned ($(grep -c . <<<"$images") images)"
  fi

  # CustomResourceDefinitions are skipped: they come from upstream charts and the
  # schema catalog has no schema for the CRD object itself.
  if kubeconform -strict -summary -kubernetes-version 1.36.0 \
      -skip CustomResourceDefinition \
      -schema-location default \
      -schema-location 'https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json' \
      < "$rendered"; then
    pass "rendered manifests validate (kubeconform)"
  else
    fail "rendered manifests (kubeconform)"
  fi
fi

# --- 4b. Documentation: relative links in Markdown point to existing files/anchors -
# GitHub-style anchor of a heading: lowercase, drop punctuation, spaces → "-".
heading_anchor() { tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9 _-]//g; s/ /-/g'; }
links_ok=1
while IFS= read -r md; do
  dir="$(dirname "$md")"
  # Inline links ](target), skipping external URLs and mailto.
  while IFS= read -r target; do
    case "$target" in http*|mailto:*|"") continue ;; esac
    path="${target%%#*}" anchor=""
    [[ "$target" == *"#"* ]] && anchor="${target#*#}"
    file="$md"
    if [ -n "$path" ]; then
      file="$dir/$path"
      [ -e "$file" ] || { fail "$md: broken link → $target"; links_ok=0; continue; }
    fi
    if [ -n "$anchor" ] && [ -f "$file" ]; then
      grep -E '^#{1,6} ' "$file" | sed -E 's/^#+ //' | heading_anchor | grep -x -- "$anchor" >/dev/null \
        || { fail "$md: missing anchor → $target"; links_ok=0; }
    fi
  done < <(grep -oE '\]\([^)]+\)' "$md" | sed -E 's/^\]\(//; s/\)$//; s/ .*//')
done < <(repo_files '*.md')
[ "$links_ok" = 1 ] && pass "Markdown links resolve ($(repo_files '*.md' | grep -c .) files)"

# --- 5. Portability: nothing provider-specific in the platform layer (plan §4) -
platform_paths=(apps bootstrap platform)
for env_dir in clusters/*/; do platform_paths+=("$env_dir/values.yaml" "$env_dir/overrides"); done
existing=()
for p in "${platform_paths[@]}"; do [ -e "$p" ] && existing+=("$p"); done
if [ ${#existing[@]} -gt 0 ] && grep -rnE 'helm\.cattle\.io|multipass|/var/lib/rancher' "${existing[@]}"; then
  fail "provider-specific reference in the platform layer (see lines above; it belongs in infra/)"
else
  pass "platform layer is provider-agnostic"
fi

# --- 6. Configuration in one place: the GitHub owner (plan §5) ------------------
# Code and config never write the owner in a GitHub or GHCR reference: they derive it from
# github.owner in clusters/<env>/values.yaml. Docs and specs may mention it.
owner_ok=1
for env_dir in clusters/*/; do
  owner="$(yq -r '.github.owner // ""' "$env_dir/values.yaml" 2>/dev/null)"
  [ -n "$owner" ] || { fail "$env_dir/values.yaml: github.owner is missing"; owner_ok=0; continue; }
  while IFS= read -r f; do
    [ -f "$f" ] || continue
    case "$f" in clusters/*/values.yaml) continue ;; esac
    if grep -nE "(github\.com[:/]|ghcr\.io/)$owner/" "$f"; then
      fail "$f writes the owner '$owner' (derive it from github.owner)"; owner_ok=0
    fi
  done < <(repo_files apps bootstrap platform scripts infra clusters Makefile .github .githooks)
done
[ "$owner_ok" = 1 ] && pass "repo owner only in clusters/<env>/values.yaml (github.owner)"

# --- 7. Environment identity: every environment names itself (plan §5.1) --------
ident_ok=1
for env_dir in clusters/*/; do
  for key in .env .cluster.name; do
    [ -n "$(yq -r "$key // \"\"" "$env_dir/values.yaml")" ] || { fail "$env_dir/values.yaml: $key is missing"; ident_ok=0; }
  done
done
[ "$ident_ok" = 1 ] && pass "every environment defines env and cluster.name"

# --- 8. TechDocs: every page in mkdocs.yml's nav exists in docs/ (phase 1, T11) ------
if [ -f mkdocs.yml ]; then
  nav_ok=1
  while IFS= read -r page; do
    [ -f "docs/$page" ] || { fail "mkdocs.yml: nav page docs/$page does not exist"; nav_ok=0; }
  done < <(yq -r '.nav[] | .. | select(tag == "!!str")' mkdocs.yml)
  [ "$nav_ok" = 1 ] && pass "mkdocs.yml nav pages exist ($(yq -r '[.nav[] | .. | select(tag == "!!str")] | length' mkdocs.yml) pages)"
fi

echo
if ((failed)); then echo "lint FAILED"; exit 1; fi
echo "lint OK"
