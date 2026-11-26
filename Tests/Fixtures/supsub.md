# Sub/superscript corpus

Fixture for the subscript and superscript shorthand (`H~2~O`, `x^2^`), shared by the Core tests (`SupSubTests`) and the editor tests. Every `##` heading is one row: `## <id> <expected>`, then the Markdown under test up to the next heading. `<expected>` is `none` (nothing is a subscript, superscript or strikethrough) or the runs in document order, each `sub:"text"`, `sup:"text"` or `strike:"text"`, where the text is what a reader sees inside the run (the delimiters and any other syntax removed). The editor's spans and the export's `<sub>`, `<sup>` and `<del>` must both read each row this way.

## sub-basic sub:"2"

H~2~O

## strike-gfm-space strike:"two words"

~two words~

## strike-double strike:"x"

~~x~~

## strike-double-word strike:"H2O"

~~H2O~~

## strike-middle strike:"b c"

a~b c~d

## sub-italic sub:"a"

~*a*~

## sub-in-bold sub:"2"

**~2~**

## sub-around-bold sub:"2"

~**2**~

## sub-and-strike sub:"2" strike:"gone"

H~2~O and ~~gone~~

## sub-two sub:"1" sub:"2"

a~1~b~2~c

## sup-basic sup:"2"

x^2^

## sup-two-digit sup:"10"

2^10^

## sup-whitespace none

x^2 and y^3

## sup-empty none

a^^b

## sup-pairs sup:"b" sup:"d"

a^b^c^d^

## sup-footnote none

Text[^1] here.

[^1]: the note

## sup-footnote-named none

Text[^note] here.

[^note]: the note

## sup-after-footnote sup:"2"

x^2^ [^1]

## sup-code none

`x^2^`

## sup-code-inside none

^a`b`c^

## sup-math none

$x^2^$

## sup-math-block none

$$x^2^$$

## sup-escaped none

\^x^

## sup-escaped-closer sup:"c"

a\^b^c^

## sup-italic sup:"a"

^*a*^

## sup-bold-outside sup:"2"

**x^2^**

## sup-in-link-text sup:"2"

[x^2^](https://example.com)

## sup-in-link-destination none

[x](https://example.com/a^b^c)

## sup-in-autolink none

<https://example.com/a^b^c>

## sup-in-bare-url none

see https://example.com/a^b^c now

## sup-raw-html none

<span title="a^b^c">x</span>

## sup-html-text sup:"2"

<span>x^2^</span>

## sup-and-sub sup:"2" sub:"1"

x^2^ and y~1~

## sup-and-highlight sup:"2"

==x^2^==

## sup-in-heading-text sup:"2"

### Area m^2^

## sup-lone none

a ^ b ^ c

## sup-single none

x^2

## sup-adjacent-footnotes none

Text[^1][^2] here.

[^1]: one

[^2]: two

## sup-around-link none

x^a[b](u)c^ y

## sup-inside-link-text sup:"2"

x [a^2^](u) y

## sup-ending-in-link none

x^a [b^c](u) y^

## sup-before-footnote none

O(2^n)[^1]

[^1]: one

## sup-then-footnote sup:"2"

x^2^[^1]

[^1]: one

## sup-footnote-only none

See[^1] and[^2].

[^1]: one

[^2]: two

## sup-caret-footnote-closer none

a^b[^1]c^ d

[^1]: one

## sup-footnote-definition none

[^note]: plain text

Body[^note].

## sup-footnote-definition-tail none

[^note]: E=mc^2^

Body[^note].
