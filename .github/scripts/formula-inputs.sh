#!/usr/bin/env bash
set -euo pipefail

# The Formula files are the registry. Formulae are discovered from
# Formula/*.rb in the working tree, dependency order comes from their in-tap
# depends_on lines, and bottle platforms come from their depends_on :linux
# or :macos requirements. Run from the repository root.

formula_path() {
  if [[ ! -f "Formula/$1.rb" ]]; then
    printf 'unknown formula: %s\n' "$1" >&2
    return 1
  fi
  printf 'Formula/%s.rb\n' "$1"
}

tap_dependencies() {
  local dep
  while IFS= read -r dep; do
    if [[ -f "Formula/$dep.rb" ]]; then
      printf '%s\n' "$dep"
    fi
  done < <(sed -n 's/^[[:space:]]*depends_on "\([^"]*\)".*/\1/p' "Formula/$1.rb")
}

# Lists every Formula in the tap, dependencies before their dependents.
all_formulas() {
  local paths=(Formula/*.rb)
  if [[ ! -e "${paths[0]}" ]]; then
    printf 'no Formula/*.rb files found; run from the repository root\n' >&2
    return 1
  fi

  local path name dep
  for path in "${paths[@]}"; do
    name="$(basename "$path" .rb)"
    printf '%s %s\n' "$name" "$name"
    while IFS= read -r dep; do
      printf '%s %s\n' "$dep" "$name"
    done < <(tap_dependencies "$name")
  done | tsort
}

mapfile -t FORMULAS < <(all_formulas)
if [[ "${#FORMULAS[@]}" -eq 0 ]]; then
  printf 'no formulas discovered\n' >&2
  exit 1
fi

formula_expected_tags() {
  local path
  local tags=()
  path="$(formula_path "$1")"

  if ! grep -Eq '^[[:space:]]*depends_on :macos([[:space:]]|$)' "$path"; then
    tags+=(arm64_linux x86_64_linux)
  fi
  if ! grep -Eq '^[[:space:]]*depends_on :linux([[:space:]]|$)' "$path"; then
    tags+=(arm64_tahoe)
  fi
  if [[ "${#tags[@]}" -eq 0 ]]; then
    printf '%s declares no supported bottle platform\n' "$1" >&2
    return 1
  fi

  printf '%s\n' "${tags[@]}" | sort | xargs
}

formula_expected_count() {
  formula_expected_tags "$1" | wc -w | tr -d ' '
}

formulas_for_tag() {
  local tag="$1"
  shift

  local formula
  local tags
  local matched=()
  for formula in "$@"; do
    tags=" $(formula_expected_tags "$formula") "
    if [[ "$tags" == *" $tag "* ]]; then
      matched+=("$formula")
    fi
  done

  (IFS=,; printf '%s' "${matched[*]-}")
}

test_matrix() {
  jq -cn \
    --arg x86_64_linux "$(formulas_for_tag x86_64_linux "$@")" \
    --arg arm64_linux "$(formulas_for_tag arm64_linux "$@")" \
    --arg arm64_tahoe "$(formulas_for_tag arm64_tahoe "$@")" \
    '{include: ([
      {platform: "linux-x86_64", runner: "ubuntu-24.04",
       container: "ghcr.io/homebrew/brew:main",
       uname_os: "Linux", uname_arch: "x86_64", formulae: $x86_64_linux},
      {platform: "linux-arm64", runner: "ubuntu-24.04-arm",
       container: "ghcr.io/homebrew/brew:main",
       uname_os: "Linux", uname_arch: "aarch64", formulae: $arm64_linux},
      {platform: "macos-26-arm64", runner: "macos-26",
       uname_os: "Darwin", uname_arch: "arm64", formulae: $arm64_tahoe}
    ] | map(select(.formulae != "")))}'
}

strip_bottle_block() {
  awk '
    !skipping && /^[[:space:]]*bottle do[[:space:]]*$/ {
      skipping = 1
      next
    }
    skipping && /^[[:space:]]*end[[:space:]]*$/ {
      skipping = 0
      next
    }
    !skipping {
      print
    }
  '
}

normalized_formula_at_ref() {
  local ref="$1"
  local formula="$2"
  local path
  path="$(formula_path "$formula")"

  if git cat-file -e "$ref:$path" 2>/dev/null; then
    git show "$ref:$path" | strip_bottle_block | sed '/^[[:space:]]*$/d'
  else
    printf '__missing_formula__ %s\n' "$path"
  fi
}

formula_input_changed() {
  local base="$1"
  local head="$2"
  local formula="$3"
  local before
  local after
  before="$(mktemp)"
  after="$(mktemp)"

  normalized_formula_at_ref "$base" "$formula" >"$before"
  normalized_formula_at_ref "$head" "$formula" >"$after"

  if cmp -s "$before" "$after"; then
    rm -f "$before" "$after"
    return 1
  fi

  rm -f "$before" "$after"
  return 0
}

changed_formulas() {
  local base="$1"
  local head="$2"
  local formula

  for formula in "${FORMULAS[@]}"; do
    if formula_input_changed "$base" "$head" "$formula"; then
      printf '%s\n' "$formula"
    fi
  done
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  cmd="${1:-}"
  case "$cmd" in
    changed)
      changed_formulas "$2" "$3"
      ;;
    dispatch)
      if [[ "$2" == "all" ]]; then
        printf '%s\n' "${FORMULAS[@]}"
      else
        formula_path "$2" >/dev/null
        printf '%s\n' "$2"
      fi
      ;;
    expected-count)
      formula_expected_count "$2"
      ;;
    expected-tags)
      formula_expected_tags "$2"
      ;;
    input-changed)
      formula_input_changed "$2" "$3" "$4"
      ;;
    list)
      printf '%s\n' "${FORMULAS[@]}"
      ;;
    matrix)
      shift
      test_matrix "$@"
      ;;
    path)
      formula_path "$2"
      ;;
    *)
      printf 'usage: %s {changed|dispatch|expected-count|expected-tags|input-changed|list|matrix|path} ...\n' "$0" >&2
      exit 2
      ;;
  esac
fi
