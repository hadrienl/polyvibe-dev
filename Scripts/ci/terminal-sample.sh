#!/usr/bin/env bash
# What the terminal of the interface proof shows for its screenshots (#503): text styles, the 16,
# 256 and 24-bit colours, and wide, emoji and combining characters each above a ruler of plain
# ones — every `|` of a pair must fall in the same column.
set -u

printf '\e[1mbold\e[0m \e[3mitalic\e[0m \e[4munderline\e[0m \e[4:3mcurly\e[0m \e[21mdouble\e[0m '
printf '\e[9mstrike\e[0m \e[7mreverse\e[0m \e[2mdim\e[0m \e[1;31mbold red\e[0m\n'

for i in $(seq 0 15); do printf '\e[48;5;%dm   ' "$i"; done
printf '\e[0m\n'
for row in 0 1 2 3 4 5; do
  for column in $(seq 0 35); do printf '\e[48;5;%dm ' $((16 + row * 36 + column)); done
  printf '\e[0m '
  [[ $row -lt 4 ]] && for grey in $(seq 0 5); do printf '\e[48;5;%dm ' $((232 + row * 6 + grey)); done
  printf '\e[0m\n'
done
for column in $(seq 0 71); do
  printf '\e[48;2;%d;%d;%dm ' $((column * 255 / 71)) $((255 - column * 255 / 71)) 128
done
printf '\e[0m\n'

printf '|漢字|かな|한글|\n'
printf '|abcd|efgh|ijkl|\n'
printf '|😀|👍🏽|🇫🇷|❤️|\n'
printf '|ab|cd|ef|gh|\n'
printf '|e\xcc\x81|n\xcc\x83|a\xcc\x8a|\n'
printf '|e|n|a|\n'
printf '┌──────┬──────┐\n│ box  │ grid │\n└──────┴──────┘\n'
printf '\e]8;;https://example.com/polyvibe\e\\an OSC 8 link\e]8;;\e\\ and https://example.com\n'
