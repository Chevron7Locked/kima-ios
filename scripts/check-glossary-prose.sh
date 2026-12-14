#!/bin/sh
# Advisory glossary-prose check of GLOSSARY.md rulings: flags a comment that names main playback with the banned
# term, and an isPlaying* let/var assigned from an audible body in Kima/Features/ (GLOSSARY.md calls that audible).
# Advisory: prints hits to stderr, always exits 0.
# Usage: check-glossary-prose.sh [file...] — with no args, checks the staged .swift files.
set -u

if [ "$#" -gt 0 ]; then
    files=$(printf '%s\n' "$@")
else
    files=$(git diff --cached --name-only --diff-filter=ACMR | grep '\.swift$' || true)
fi
[ -z "${files:-}" ] && exit 0

hits=$(printf '%s\n' "$files" | while IFS= read -r f; do
    [ -f "$f" ] || continue
    grep -nE '(///|//)' "$f" | grep -iE '[[:<:]]main player[[:>:]]' | sed "s|^|$f:|" || true
done)

# (grep filter, not a case: bash 3.2 — the macOS /bin/sh — closes $( ) early on a case pattern's paren)
feat_files=$(printf '%s\n' "$files" | grep -E '(^|/)Kima/Features/' || true)

audible_hits=$(printf '%s\n' "$feat_files" | while IFS= read -r f; do
    [ -f "$f" ] || continue
    grep -nE '(let|var)[[:space:]]+isPlaying' "$f" | grep -E '=[^=]' \
        | grep -iE 'audible|isWaitingForAudio' | sed "s|^|$f:|" || true
done)

if [ -n "$hits" ]; then
    printf '%s\n%s\n' \
        'glossary-prose (advisory): a comment says "main player"; GLOSSARY.md calls it main playback:' \
        "$hits" >&2
fi
if [ -n "$audible_hits" ]; then
    printf '%s\n%s\n' \
        'glossary-prose (advisory): isPlaying assigned from an audible body; GLOSSARY.md names that state audible:' \
        "$audible_hits" >&2
fi
exit 0
