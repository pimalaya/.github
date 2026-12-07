#!/bin/sh
# Checks the layout rules of GUIDELINES.md that rustfmt cannot enforce, on
# every .rs file under src/, tests/ and examples/ of a crate:
#
#   inline-001  the file opens with a `//! # Title` header (after any `#![..]`
#               inner attributes);
#   crate-004   imports come in blocks core, alloc, std, third-party, crate,
#               one blank line between blocks, one `use` per crate per block
#               (a second one only behind a `#[cfg]`), never `super::`;
#   crate-010   consts first (pub then private), the file's own `*Error`
#               types and their impls next, each type followed by its
#               inherent impl then its trait impls, `mod tests` last.
#
# The item order check is a heuristic over top-level items (column 0).
#
# Usage: check-rust-layout.sh <crate-dir>
# Prints `file:line: rule: message` per hit, exits 1 on any hit.

set -u

if [ $# -ne 1 ] || [ ! -d "$1" ]; then
    echo "usage: $0 <crate-dir>" >&2
    exit 2
fi

cd "$1" || exit 2

files=$(find src tests examples -name '*.rs' -type f 2>/dev/null | sort)
[ -n "$files" ] || exit 0

# The `*Error` types each file implements `Error` for: only those count
# as the file's own error, a wire resource named `*Error` does not.
# shellcheck disable=SC2086
errors=$(grep -HoE 'impl(<[^>]*>)? +((core|std)::error::)?Error +for +[A-Za-z0-9_]+' $files |
    sed -E 's/^([^:]+):.* for +([A-Za-z0-9_]+)$/\1:\2/' | tr '\n' ' ')

# shellcheck disable=SC2086
awk -v errors="$errors" '
BEGIN {
    n = split(errors, list, " ")
    for (i = 1; i <= n; i++) errset[list[i]] = 1
}

function hit(line, rule, msg) {
    printf "%s:%d: %s: %s\n", FILENAME, line, rule, msg
    hits++
}

function class_of(path,    root) {
    root = path
    sub(/^::/, "", root)
    sub(/[:;{ ].*$/, "", root)
    if (root == "core") return 0
    if (root == "alloc") return 1
    if (root == "std") return 2
    if (root == "crate" || root == "self") return 4
    if (root == "super") return 5
    return 3
}

function root_of(path,    root) {
    root = path
    sub(/^::/, "", root)
    sub(/[:;{ ].*$/, "", root)
    return root
}

# Closes the import block of the given indent level.
function end_block(ind) {
    if (bopen[ind]) {
        bopen[ind] = 0
        delete_roots(ind)
    }
}

function delete_roots(ind,    k) {
    for (k in seen) {
        if (index(k, ind SUBSEP) == 1) delete seen[k]
    }
}

# Closes the import section of the given indent level.
function end_section(ind) {
    end_block(ind)
    sopen[ind] = 0
    sclass[ind] = -1
}

function strip_generics(s,    prev) {
    gsub(/->/, "", s)
    do {
        prev = s
        gsub(/<[^<>]*>/, "", s)
    } while (s != prev)
    return s
}

function last_ident(s) {
    sub(/[ \t{].*$/, "", s)
    gsub(/[&*]/, "", s)
    sub(/^(mut |dyn )/, "", s)
    sub(/^.*::/, "", s)
    return s
}

# Returns the self type of an impl header (generics stripped), and sets
# impl_trait to 1 for a trait impl.
function impl_target(h,    s, p) {
    s = strip_generics(h)
    sub(/^(unsafe )?impl[ \t]*/, "", s)
    sub(/[ \t]+where[ \t].*$/, "", s)
    sub(/[ \t]*\{.*$/, "", s)
    p = index(s, " for ")
    if (p > 0) {
        impl_trait = 1
        s = substr(s, p + 5)
    } else {
        impl_trait = 0
    }
    gsub(/^[ \t]+/, "", s)
    gsub(/[&]/, "", s)
    sub(/^\x27[a-z_]+ /, "", s)
    sub(/^(mut|dyn) /, "", s)
    sub(/^.*::/, "", s)
    sub(/[^A-Za-z0-9_].*$/, "", s)
    return s
}

function is_error_name(n) {
    return n ~ /Error$/ && ((FILENAME ":" n) in errset)
}

function new_file() {
    header_seen = 0
    header_done = 0
    for (k in bopen) delete bopen[k]
    for (k in sopen) delete sopen[k]
    for (k in sclass) delete sclass[k]
    for (k in seen) delete seen[k]
    for (k in declared) delete declared[k]
    for (k in traited) delete traited[k]
    for (k in localmod) delete localmod[k]
    in_use = 0
    attr_cfg = 0
    pending_impl = ""
    owner = ""
    nonconst_seen = 0
    const_rank = 0
    tests_line = 0
    first_nonerror = 0
    in_macro = 0
}

FNR == 1 {
    new_file()
}

# Header (inline-001).
!header_done {
    if ($0 ~ /^#!\[/ || $0 ~ /^[ \t]*$/) next
    header_done = 1
    if ($0 !~ /^\/\/! # /) hit(FNR, "inline-001", "missing //! # Title header")
}

# Skips comments and docs everywhere below.
/^[ \t]*\/\// { next }

# Skips macro bodies: their expansion is not the layout of the file.
in_macro {
    if ($0 ~ /^}/) in_macro = 0
    next
}

/^(#\[macro_export\] )?macro_rules!/ {
    if ($0 !~ /}[ \t]*$/) in_macro = 1
    next
}

{
    match($0, /^[ \t]*/)
    ind = substr($0, 1, RLENGTH)
    body = substr($0, RLENGTH + 1)
}

# Continuation of a multi-line use: wait for the semicolon.
in_use {
    if (body ~ /;[ \t]*$/) in_use = 0
    next
}

# Imports (crate-004).
body ~ /^(pub(\([^)]*\))? )?use / {
    path = body
    sub(/^(pub(\([^)]*\))? )?use[ \t]+/, "", path)
    c = class_of(path)
    r = root_of(path)
    if (path ~ /^(super|self::super)/ || path ~ /[{ ,]super::/) {
        hit(FNR, "crate-004", "super:: import, go through crate::")
    }
    if (c == 5) c = 4
    if (ind == "" && (r in localmod)) {
        hit(FNR, "crate-004", "in-crate path `" r "` without crate::")
    }
    if (!sopen[ind]) {
        sopen[ind] = 1
        sclass[ind] = -1
    }
    if (bopen[ind] && c != bclass[ind]) {
        hit(FNR, "crate-004", "no blank line between import blocks")
        delete_roots(ind)
    }
    if (c < sclass[ind]) {
        hit(FNR, "crate-004", "import of `" r "` after a later block")
    }
    if (!attr_cfg) {
        if ((ind SUBSEP r) in seen) {
            hit(FNR, "crate-004", "second use of `" r "` in one block, merge them")
        }
        seen[ind, r] = 1
    }
    bopen[ind] = 1
    bclass[ind] = c
    if (c > sclass[ind]) sclass[ind] = c
    attr_cfg = 0
    if (body !~ /;[ \t]*$/) in_use = 1
    next
}

/^[ \t]*$/ {
    for (k in bopen) end_block(k)
    next
}

/^[ \t]*#\[/ {
    if (body ~ /^#\[cfg/) attr_cfg = 1
    next
}

{
    attr_cfg = 0
    end_section(ind)
}

# Item order (crate-010): top-level items only.
ind != "" { next }

/^(pub(\([^)]*\))? )?(const|static) [A-Z_0-9]+[ \t]*:/ {
    if (tests_line) hit(FNR, "crate-010", "item after the tests module")
    if (nonconst_seen) {
        hit(FNR, "crate-010", "const after other items, move it under the imports")
    } else {
        rank = body ~ /^pub / ? 0 : body ~ /^pub\(/ ? 1 : 2
        if (rank < const_rank) {
            hit(FNR, "crate-010", "const more visible than the one above it")
        }
        if (rank > const_rank) const_rank = rank
    }
    next
}

/^(pub(\([^)]*\))? )?mod [a-z_0-9]+[ \t]*;/ {
    s = body
    sub(/^(pub(\([^)]*\))? )?mod[ \t]+/, "", s)
    sub(/[^a-z_0-9].*$/, "", s)
    localmod[s] = 1
    next
}
/^extern crate / { next }
/^[a-z_][a-z_0-9]*![ \t]*[({[]/ { next }

/^(pub(\([^)]*\))? )?mod [a-z_0-9]+[ \t]*\{/ {
    if (body ~ /mod tests[ \t]*\{/) {
        if (tests_line) hit(FNR, "crate-010", "item after the tests module")
        tests_line = FNR
    } else {
        if (tests_line) hit(FNR, "crate-010", "item after the tests module")
        nonconst_seen = 1
    }
    next
}

/^(pub(\([^)]*\))? )?(struct|enum|union|trait|type) / {
    if (tests_line) hit(FNR, "crate-010", "item after the tests module")
    nonconst_seen = 1
    s = body
    sub(/^(pub(\([^)]*\))? )?(struct|enum|union|trait|type)[ \t]+/, "", s)
    sub(/[^A-Za-z0-9_].*$/, "", s)
    if (!is_error_name(s) && !first_nonerror) {
        first_nonerror = FNR
        first_nonerror_name = s
    }
    if (is_error_name(s) && first_nonerror) {
        hit(FNR, "crate-010", "error `" s "` after `" first_nonerror_name "` (line " first_nonerror "), errors come first")
        first_nonerror = 0
    }
    declared[s] = FNR
    owner = s
    next
}

/^(pub(\([^)]*\))? )?((const|async|unsafe|extern( "[A-Za-z]+")?) )*fn / {
    if (tests_line) hit(FNR, "crate-010", "item after the tests module")
    nonconst_seen = 1
    if (!first_nonerror) {
        first_nonerror = FNR
        s = body
        sub(/^.*fn[ \t]+/, "", s)
        sub(/[^A-Za-z0-9_].*$/, "", s)
        first_nonerror_name = s
    }
    owner = ""
    next
}

/^(unsafe )?impl[ \t<]/ {
    if (tests_line) hit(FNR, "crate-010", "item after the tests module")
    nonconst_seen = 1
    pending_impl = body
    pending_line = FNR
    if (body !~ /\{/ && body !~ /;[ \t]*$/) next
}

pending_impl != "" && pending_line != FNR {
    pending_impl = pending_impl " " body
    if (body !~ /\{/ && body !~ /;[ \t]*$/) next
}

pending_impl != "" {
    t = impl_target(pending_impl)
    line = pending_line
    pending_impl = ""
    if (!(t in declared)) next
    if (impl_trait) {
        traited[t] = line
    } else {
        if (t in traited) {
            hit(line, "crate-010", "inherent impl of `" t "` after its trait impl (line " traited[t] ")")
        }
    }
    if (owner != t) {
        hit(line, "crate-010", "impl of `" t "` not right under its type (line " declared[t] ")")
    }
    owner = t
    next
}


END { exit hits > 0 ? 1 : 0 }
' $files
