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

## sup-footnote-definition-prose sup:"2"

[^note]: The formula E=mc^2^ holds.

Body[^note].

## sup-footnote-definition-prose-short sup:"2"

[^note]: E=mc^2^ holds

Body[^note].

## sup-footnote-definition-single-token sup:"2"

[^note]: E=mc^2^

Body[^note].

## sup-footnote-definition-beside-unused sup:"2"

Body[^note].

[^note]: E=mc^2^

[^spare]: never used

## sup-footnote-definition-list sup:"2"

- [^note]: The formula E=mc^2^ holds.

## sup-footnote-definition-quote sup:"2"

> [^note]: The formula E=mc^2^ holds.

## sup-starting-before-link none

x^a[b^c](u) y

## sup-ending-inside-link none

x^a[b^](u) y

## sup-starting-inside-link none

x [a^b](u)c^ y

## sup-across-two-links none

[a^b](u) [c^d](v)

## sup-after-link sup:"2"

[a](u) x^2^

## sup-starting-before-reference none

x^a[b^c][r] y

[r]: u

## sup-starting-before-shortcut none

x^a[b^c] y

[b^c]: u

## sup-inside-reference sup:"2"

x [a^2^][r] y

[r]: u

## sup-inside-shortcut sup:"2"

x [a^2^] y

[a^2^]: u

## sup-inside-collapsed-reference sup:"2"

x [a^2^][] y

[a^2^]: u

## sup-in-image-alt none

![x^2^](a.png)

## sup-entity-caret none

a&#94;x^ b

## sup-escaped-closer-only none

x^a\^ b

## sup-escaped-backslash sup:"x"

a\\^x^ b

## sup-code-after sup:"2"

x^2^ `y^3^`

## sup-in-table-cell sup:"2" sup:"3"

| a^2^ | b |
| --- | --- |
| c | d^3^ |

## sup-table-pipeless sup:"2"

a | b
--- | ---
x^2^ | y

## sup-bold-inside sup:"a"

^**a**^

## sup-in-callout-title sup:"2"

> [!NOTE] E=mc^2^
> body

## sup-in-callout-body sup:"2"

> [!NOTE]
> E=mc^2^

## sup-in-list-item sup:"2"

- x^2^

## sup-in-quote sup:"2"

> x^2^

## sup-in-heading-with-id sup:"2"

### Area m^2^ {#area}

## sup-lazy-line sup:"2"

> a
b x^2^ `c^d^`

## sup-after-hard-break sup:"2"

a\
b `c^d^` x^2^

## sup-indented-continuation sup:"2"

foo
   bar `c^d^` x^2^

## sup-text-cmark-drops sup:"ab"

x^ab^[^1][a^2^](u)

## sup-and-sub-in-table sup:"2" sub:"y"

| a | b |
| --- | --- |
| x^2^ ~y~ | z |

## sup-task-continuation sup:"1" sup:"2"

- [ ] task^1^
  cont^2^

## sub-task-continuation sub:"2" sup:"3"

- [x] water
  H~2~O and x^3^

## sup-task-second-paragraph sup:"2"

- [ ] a

  para
  line x^2^

## sup-tab-continuation sup:"1" sup:"2"

- a

	b^1^
	c^2^

## sup-tab-ordered-continuation sup:"2"

1. a

	b
	c `d^e^` x^2^

## sup-after-code-backslash sup:"2" sup:"3"

`a\
b` x^2^
y^3^

## sup-after-html-backslash sup:"2" sup:"3"

<a href="x\
y">t</a> x^2^
y^3^

## sup-after-entity sup:"2"

a &lt; b^2^ and c < d

## sup-after-entity-and-literal sup:"10"

&copy; 2^10^ © x

## sup-after-numeric-entity sup:"2"

a &#60; b^2^ and c < d

## sup-table-escaped-pipe sup:"1" sup:"2"

| a^1^ | b\|c^2^ |
| --- | --- |

## sup-table-escaped-pipes-body sup:"3" sub:"4"

| a | b |
| --- | --- |
| p\|\|q x^3^ | y~4~ |

## sup-then-adjacent-footnotes sup:"2" sup:"2" sup:"2" sup:"2"

E=mc^2^[^1][^2] and a^2^+b^2^=c^2^

[^1]: One.
[^2]: Two.

## sup-then-adjacent-footnotes-undefined sup:"2" sup:"3"

x^2^[^1][^2] y^3^

## sup-then-adjacent-footnotes-numbers sup:"10" sup:"11"

2^10^[^1][^2] = 1024 and 2^11^[^3] = 2048

## sup-then-adjacent-footnotes-three sup:"2" sup:"3" sup:"4"

x^2^[^a][^b]. Then y^3^ and z^4^

## sup-then-adjacent-footnotes-units sup:"2" sup:"3"

area in m^2^[^1][^2], volume in m^3^

## sup-then-adjacent-links sup:"2" sup:"3" sup:"4"

x^2^[a][b] y^3^ and z^4^

## sup-then-adjacent-links-defined sup:"2" sup:"3"

x^2^[a][b] y^3^

[a]: https://e.com/a
[b]: https://e.com/b

## sup-then-adjacent-footnotes-entity sup:"2" sup:"2" sup:"2" sup:"2"

a &lt; E=mc^2^[^1][^2] and a^2^+b^2^=c^2^ < d

[^1]: One.
[^2]: Two.

## sup-entity-after-adjacent-footnotes sup:"2" sup:"3"

x^2^[^1][^2] &lt; y^3^ < z

## sub-table-escaped-pipe-cjk sub:"2"

| p\|水~2~ |
| --- |

## sub-table-escaped-pipe-accents sub:"3"

| p\|éé~3~ |
| --- |

## sub-table-escaped-pipe-emoji sub:"3"

| p\|😀~3~ |
| --- |

## sup-between-double-escapes sup:"2"

\*\*x^2^\*\*

## sup-between-single-escapes sup:"2"

\_^2^\_

## sup-after-escaped-carets sup:"2"

\^\^x^2^

## sup-after-double-escape-line-end sup:"2"

Use \*\*kwargs for O(n^2^) and \*args\*

## sup-after-escaped-angle-brackets sup:"2"

\<div\> x^2^ \<

## sup-emphasis-after-escaped-caret sup:"2"

\_^\_ x^*2*^

## sup-smart-apostrophe-quote sup:"2"

it's "x^2^"

## sup-smart-single-quotes sup:"2" sup:"3"

the 'm^2^' unit isn't 'm^3^'

## sup-smart-dashes sup:"2"

He wrote -- "x^2^" -- and more

## sup-smart-ellipsis sup:"2"

so... "x^2^" holds

## sup-around-footnote-reference none

^a[^1]b^ and a^b[^2]c^

[^1]: one

[^2]: two

## sup-footnote-only-reference none

[^1]

[^1]: one

## sup-then-two-footnotes sup:"2"

E=mc^2^[^1][^2]

[^1]: One.

[^2]: Two.

## sup-after-footnote-reference sup:"x"

a[^1]^x^ b

[^1]: one

## sup-in-footnote-continuation sup:"2" sup:"3"

Body[^long].

[^long]: First x^2^.

    Second y^3^.

## sup-heading-id-and-footnote sup:"2"

# E=mc^2^[^1] {#energy}

[^1]: one

