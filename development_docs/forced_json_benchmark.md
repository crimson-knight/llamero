# Forced JSON benchmark, 2026-12-08

`examples/forced_json_benchmark.cr` on a Mac Studio (M2 Ultra, 64 GB). "Forced"
rules out every token that breaks the JSON Schema. "Asked" only states the
schema in the prompt and parses the reply. A run passes when every field is right.

## What it shows

- Forced output was readable in all but 2 of 583 tries; those 2 ran out of tokens.
- Small models gain the most: Gemma 3 1B went from 0 to 24 and 25 of 25 on
  contact and ticket extraction.
- The 1.5B and 30B coders already write good JSON. Forcing costs them 4 to 14% of
  generation speed. The 1.5B still finishes extraction sooner, because forced
  JSON is more compact; the 30B takes up to 11% longer.

## Limits

- Forcing starts the answer with JSON, so a model that thinks first cannot. Qwen3
  0.6B passed fewer code runs forced (0 of 25) than asked (8 of 25).
- A model that forgets to escape a quote inside text ends the field early. Asked,
  the same mistake is unreadable JSON. Gemma 3 1B did this on the code task.
- The code task checks for a `def` line and a line break, not working Crystal.
- Forcing fixes the shape, not the values: Gemma 3 1B got the invoice wrong in
  every forced run, in JSON that parsed.

## Raw output

```
mlx-community--Qwen3-0.6B-4bit, 25 runs per row, up to 3 tries each, temperature 0.7
invoice  forced  passed 25/25  first try 25/25  unreadable 0/25  215 ms per run  42 tokens per try  207.4 tokens/s
invoice  asked   passed 21/25  first try 11/25  unreadable 23/45  2734 ms per run  436 tokens per try  288.4 tokens/s
contact  forced  passed 25/25  first try 23/25  unreadable 0/28  186 ms per run  33 tokens per try  207.8 tokens/s
contact  asked   passed 14/25  first try 9/25  unreadable 41/56  2686 ms per run  398 tokens per try  333.5 tokens/s
ticket   forced  passed 23/25  first try 16/25  unreadable 0/38  264 ms per run  36 tokens per try  214.6 tokens/s
ticket   asked   passed 20/25  first try 13/25  unreadable 23/46  2642 ms per run  477 tokens per try  333.8 tokens/s
code     forced  passed 0/25  first try 0/25  unreadable 2/75  953 ms per run  78 tokens per try  249.2 tokens/s
code     asked   passed 8/25  first try 3/25  unreadable 52/65  4337 ms per run  559 tokens per try  336.5 tokens/s
mlx-community--gemma-3-1b-it-4bit, 25 runs per row, up to 3 tries each, temperature 0.7
invoice  forced  passed 0/25  first try 0/25  unreadable 0/75  1919 ms per run  45 tokens per try  149.9 tokens/s
invoice  asked   passed 0/25  first try 0/25  unreadable 72/75  1917 ms per run  58 tokens per try  190.5 tokens/s
contact  forced  passed 24/25  first try 17/25  unreadable 0/37  983 ms per run  40 tokens per try  153.4 tokens/s
contact  asked   passed 0/25  first try 0/25  unreadable 75/75  1877 ms per run  39 tokens per try  174.8 tokens/s
ticket   forced  passed 25/25  first try 21/25  unreadable 0/31  1012 ms per run  56 tokens per try  163.0 tokens/s
ticket   asked   passed 0/25  first try 0/25  unreadable 75/75  2325 ms per run  57 tokens per try  189.5 tokens/s
code     forced  passed 1/25  first try 1/25  unreadable 0/73  1606 ms per run  33 tokens per try  153.5 tokens/s
code     asked   passed 9/25  first try 2/25  unreadable 42/68  2736 ms per run  138 tokens per try  204.4 tokens/s
qwen25-coder-15b-mlx, 25 runs per row, up to 3 tries each, temperature 0.7
invoice  forced  passed 25/25  first try 25/25  unreadable 0/25  383 ms per run  38 tokens per try  104.3 tokens/s
invoice  asked   passed 25/25  first try 24/25  unreadable 0/26  454 ms per run  51 tokens per try  119.8 tokens/s
contact  forced  passed 25/25  first try 25/25  unreadable 0/25  405 ms per run  41 tokens per try  102.8 tokens/s
contact  asked   passed 25/25  first try 25/25  unreadable 0/25  459 ms per run  53 tokens per try  117.5 tokens/s
ticket   forced  passed 25/25  first try 25/25  unreadable 0/25  352 ms per run  35 tokens per try  103.1 tokens/s
ticket   asked   passed 25/25  first try 25/25  unreadable 0/25  431 ms per run  51 tokens per try  119.7 tokens/s
code     forced  passed 25/25  first try 24/25  unreadable 0/26  610 ms per run  65 tokens per try  112.9 tokens/s
code     asked   passed 25/25  first try 25/25  unreadable 0/25  609 ms per run  75 tokens per try  125.7 tokens/s
qwen3-coder-30b-4bit, 25 runs per row, up to 3 tries each, temperature 0.7
invoice  forced  passed 25/25  first try 25/25  unreadable 0/25  970 ms per run  49 tokens per try  51.9 tokens/s
invoice  asked   passed 25/25  first try 25/25  unreadable 0/25  875 ms per run  49 tokens per try  56.8 tokens/s
contact  forced  passed 25/25  first try 25/25  unreadable 0/25  982 ms per run  53 tokens per try  54.3 tokens/s
contact  asked   passed 25/25  first try 24/25  unreadable 1/26  976 ms per run  52 tokens per try  56.3 tokens/s
ticket   forced  passed 25/25  first try 25/25  unreadable 0/25  939 ms per run  51 tokens per try  54.5 tokens/s
ticket   asked   passed 25/25  first try 25/25  unreadable 0/25  895 ms per run  51 tokens per try  57.1 tokens/s
code     forced  passed 25/25  first try 25/25  unreadable 0/25  1186 ms per run  74 tokens per try  63.3 tokens/s
code     asked   passed 25/25  first try 25/25  unreadable 0/25  1130 ms per run  75 tokens per try  66.7 tokens/s
```
