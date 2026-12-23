#!/bin/zsh
# Builds Glance and runs its self-tests side by side. "./test.sh live" also asks Claude a few made-up questions.
cd "${0:A:h}" || exit 1
source ./sdk.sh
swift build -c release 2>&1 | grep -E 'error:|Build complete'; [[ ${pipestatus[1]} == 0 ]] || exit 1
out=$(mktemp -d); pids=(); bad=0
for g in all $@; do .build/release/Glance --self-test $g > $out/$g 2>&1 & pids+=($!); done
for p in $pids; do wait $p || bad=1; done
cat $out/*; rm -r $out
[[ $bad == 0 ]] && echo "ALL PASSED" || { echo "SOME FAILED"; exit 1 }
