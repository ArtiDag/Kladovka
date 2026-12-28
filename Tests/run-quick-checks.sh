#!/bin/bash
# Вкладка «Быстрый ввод»: логика и окно проверяются одновременно.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/work .build/module-cache/quick
work=$(mktemp -d "$PWD/.build/work/quick.XXXXXX")
trap 'rm -rf "$work"' EXIT
sources=()
for source in Sources/NotchHub/*.swift; do
  [[ "$source" == "Sources/NotchHub/App.swift" ]] || sources+=("$source")
done
if ! swiftc -target "$(uname -m)-apple-macos13.0" -module-cache-path "$PWD/.build/module-cache/quick" -parse-as-library "${sources[@]}" \
  Tests/TestSettings.swift Tests/QuickInputChecks.swift Tests/QuickInputUIChecks.swift Tests/ReminderPhrases.swift -o "$work/quick" 2>"$work/compiler.log"; then
  grep -A3 'error' "$work/compiler.log"
  exit 1
fi
samples="$work/samples"; mkdir -p "$samples"
if say -v '?' | grep -q '^Milena'; then
  say -v Milena -o "$samples/r2.aiff" "тысяча двести пятьдесят умножить на двенадцать плюс пятнадцать процентов"
  say -v Milena -o "$samples/r10.aiff" "позвонить в сервис завтра в три часа дня"
  say -v Samantha -o "$samples/e1.aiff" "fifteen percent of eight thousand four hundred"
  say -v Samantha -o "$samples/elong.aiff" "Good morning everyone. Today we will discuss the plan for January. First, we need to close the report by Friday."
  phrase="Добрый день, коллеги. Сегодня обсуждаем план на январь. Первое: закрыть отчёт до пятницы. [[slnc 2500]] Второе: договориться о встрече с подрядчиком. [[slnc 1500]] Третье: подготовить презентацию для руководства. "
  say -v Milena -o "$samples/long.aiff" "$phrase"
  say -v Milena -o "$samples/big.aiff" "$phrase$phrase$phrase$phrase$phrase$phrase"
  afconvert -f m4af -d aac "$samples/big.aiff" "$samples/big.m4a"
  python3 -c 'import sys,wave; w=wave.open(sys.argv[1],"wb"); w.setparams((1,2,16000,0,"NONE","")); w.writeframes(bytes(160000))' "$samples/silence.wav"
  export SPEECH_SAMPLES="$samples"
fi
# Пара языков переводчика, запятые и единицы зависят от системы; проверки рассчитаны на русскую.
language=(-AppleLanguages "(ru, en)" -AppleLocale ru_RU)
"$work/quick" speech "${language[@]}" > "$work/speech.txt" 2>&1 & speech=$!
"$work/quick" logic "${language[@]}" > "$work/logic.txt" 2>&1 & logic=$!
"$work/quick" ui "${language[@]}" > "$work/ui.txt" 2>&1 & ui=$!
status=0
wait $speech || status=1
wait $logic || status=1
wait $ui || { status=1; echo "Код завершения оконной проверки: $?"; }
echo "Логика:"; cat "$work/logic.txt"
echo "Речь:"; cat "$work/speech.txt"
echo "Окно:"; cat "$work/ui.txt"
exit $status
