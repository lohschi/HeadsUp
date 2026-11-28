#!/bin/zsh
# Builds the test recordings for the learned "usual here" baseline (HeadsUpMac/SceneBaseline.swift):
#   bar.wav      chatter all the time; knock at 55 s, someone right next to you at 70 s, fire alarm at 85 s
#   library.wav  near silence; a quiet voice at 35 s
#   walkin.wav   quiet for 40 s, then a bar; knock at 80 s
#   office.wav   quiet; a conversation from 25 s to 55 s; a remark at 75 s
# Voices come from macOS `say`, the knock from ESC-50, the fire alarm from Tools/alarm-check --write-wav.
#
#   Tools/scene-check/make-mixes.sh <out-dir> <knock.wav> <fire-alarm.wav>
#   HeadsUpMac --listen-file <out-dir>/bar.wav --log --no-keychain
set -e
out=$1; knock=$2; fire=$3
mkdir -p $out
here=${0:A:h}
xcrun swiftc -O -o $out/mix $here/mix.swift
texts=(
  "So I told him the meeting was moved to Thursday, but he still showed up on Wednesday with all the slides printed out. Anyway, did you try that new place around the corner? The pasta is really good. We should go there on Friday after work."
  "No way, she actually said that? I would have left right there. Okay, but listen, the train only leaves at six in the morning, and nobody wants to get up that early on a Saturday. Maybe we just drive instead."
  "The match last night was unbelievable. Two goals in the last ten minutes, the whole stadium went crazy. I think they can really win the league this year if they keep playing like that."
  "Can I get another one of these please? Thanks. Yes, the same again. And could we see the menu one more time? Oh, and some water for the table would be great, thank you so much."
  "I have been thinking about switching jobs, to be honest. The commute is killing me, an hour each way. My friend works at a startup downtown and says they are hiring."
)
voices=(Daniel "Eddy (Englisch (USA))" "Flo (Englisch (UK))" Fred Ralph)
for i in 1 2 3 4 5; do
  t=$texts[$i]
  say -v "$voices[$i]" -r $((170 + i * 8)) -o $out/b$i.aiff "$t $t $t $t $t $t"
  afconvert -f WAVE -d LEF32@48000 -c 1 $out/b$i.aiff $out/b$i.wav
done
say -v "Flo (Englisch (USA))" -o $out/close.aiff "Excuse me! Hey, sorry, over here. Is this your bag? Hello? Can you hear me?"
say -v "Eddy (Englisch (UK))" -r 160 -o $out/quiet.aiff "Hi, sorry to bother you. Is this seat taken? Thanks."
for f in close quiet; do afconvert -f WAVE -d LEF32@48000 -c 1 $out/$f.aiff $out/$f.wav; done
cd $out
./mix bar.wav 110 0.004 b1.wav@0:0.12:loop b2.wav@3:0.12:loop b3.wav@7:0.12:loop b4.wav@1.5:0.12:loop b5.wav@5:0.12:loop \
  $knock@55:0.8 close.wav@70:0.9 $fire@85:0.5
./mix library.wav 60 0.0015 quiet.wav@35:0.12
./mix walkin.wav 100 0.0015 b1.wav@40:0.12:loop b2.wav@43:0.12:loop b3.wav@41:0.12:loop b4.wav@44:0.12:loop b5.wav@42:0.12:loop $knock@80:0.8
./mix office.wav 95 0.0015 b1.wav@25:0.25:loop:55 quiet.wav@75:0.15
