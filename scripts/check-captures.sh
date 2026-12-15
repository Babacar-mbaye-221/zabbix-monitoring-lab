#!/bin/bash
# Run from the repository root: ./scripts/check-captures.sh
# Lists every image referenced in the READMEs that is missing in docs/captures/.
missing=0
for f in $(grep -ohE 'docs/captures/[A-Za-z0-9._-]+\.(png|jpg|jpeg)' README.md README.fr.md | sort -u); do
  if [ ! -f "$f" ]; then
    echo "MISSING: $f"
    missing=1
  fi
done
[ "$missing" -eq 0 ] && echo "All referenced captures are present."
