# The shell: quoting and redirection

Both shells (the x86_64 one in `kernel.kr` and begonia's in
`boards/begonia/begonia.kr`) read quoted strings by the same rules, which live
in one place: `core/shquote.kr`. The same line must not mean two things on two
machines, and the phone is the one where nobody can check what it meant.

## Quoting

| rule | example | result |
|---|---|---|
| A `"` or `'` opens a quoted string **only at the start of a word** | `echo don't` | `don't` (the apostrophe is a character) |
| A quoted string runs to the next quote **of the same kind** | `echo "it's"` | `it's` |
| Inside it, spaces and `>` are literal | `echo "x > y"` | prints `x > y`, redirects nothing |
| Text commands drop the quote characters | `write a.txt "hello world"` | the file holds `hello world` |
| Only the quoted part loses its quotes | `write k.txt x "y"` | `x y` |
| A string that never closes **refuses the line** | `echo "abc > f` | `E335`, nothing runs, `f` is not created |

Text commands are `echo` and `write` on x86_64, and `echo` and `put` on begonia.

**Not POSIX, on purpose.** In `sh`, `echo don't > f` is an unterminated quote.
Here a quote opens only at a word's start. The first version of quote support
treated every apostrophe as an opening quote, and `echo don't > m.txt` stopped
redirecting without a word: the line ran, printed its own `>`, and created no
file.

**Quotes do not group words.** Commands still split their arguments on spaces,
so `write "a b.txt" hi` does not name a file `a b.txt`. That needs an argument
vector the dispatchers do not have, and a rule that half-applied to file names
would be worse than one that says so.
The same goes for a program's arguments, on both machines: `run`, `runup`,
`krc` and a bare `/bin` word pass the rest of the line raw, quotes included,
and the program splits it on spaces, so `run x "a b"` gives the program `"a`
and `b"`.

## Redirection (x86_64)

`<command> > <file>` writes the command's output to `file`, and `>>` appends.
The target is opened before the command runs, so a bad path is refused before
anything executes. Only a `>` outside a quoted string redirects. begonia's shell
has no redirection, so on the phone `run x > f` hands `>` and `f` to the
program as two more arguments.

## Tests

`shqtest` runs the rules' self-test on either machine (18 cases, including the
one that distinguishes reading the word-start test from the right index), and
`test.sh`'s "shell quoting" section drives the x86_64 shell end to end. Every
rule and every call site was mutated. Each mutation failed a case, after one
self-test case was found to claim coverage it did not have (`"a" "b"` does not
exercise the index it was written for; `say "" aa` does). The begonia half was
checked on the handset: `shqtest` 18/18, `echo` and `put` strip quotes,
`don't` stays literal, and an unclosed quote is refused with 335.
