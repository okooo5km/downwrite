# Math corpus

Fixture for LaTeX math (2026-11-26-latex-math), shared by the Core tests (`MathSyntaxTests`), the editor tests (`MathFixture`) and the real-app step (`SelfTestMath`). Every `##` heading is one row: `## <id> <expected>`, then the Markdown under test up to the next heading. `<expected>` is `text` (no formula), `code` (no formula, and the row is code), or one or more formulas in document order, each `<kind> "<source>"` with `<kind>` one of `inline`, `inline-display`, `block` and `fence`; a row may end with `error "<note>"`, the note the formula shows (checked where it can be typeset, not in Core). Front matter, a CRLF document and an unclosed fence at the end of a document cannot share this file; they are literals in `MathSyntaxTests`.

## euler inline "e^{i\pi}+1=0"

Euler: $e^{i\pi}+1=0$.

## subscripts inline "a_i b_i"

$a_i b_i$

## stars inline "a*b*c"

$a*b*c$

## emphasis-around inline "x*y"

*a $x*y$ b*

## double-backslash inline "x \\ y"

$x \\ y$

## prices text

$5 and $10

## costs text

costs $5.

## us-dollar text

US$5 and 10$x

## escaped-open text

\$x$

## space-after-open text

$ x$

## space-before-close text

$x $

## empty-pair text

$$

## line-break text

$x
y$

## code-span code

`$x$`

## fenced-code code

```
$x$
```

## indented-code code

    $x$

## link-text inline "x"

[$x$](u)

## link-destination text

[a](http://e.com/$x$)

## link-title text

[a](u "$x$")

## autolink text

<http://e.com/$x$>

## html-block text

<span title="$x$">

## inline-html text

a <span title="$x$">b</span>

## heading inline "x^2"

# Heading $x^2$

## inline-display-middle inline-display "x^2"

text $$x^2$$ text

## inline-display-start inline-display "x^2"

$$x^2$$ text

## list-display inline-display "x^2"

- $$x^2$$

## quote-display inline-display "x^2"

> $$x^2$$

## block-lines block "x^2"

$$
x^2
$$

## block-one-line block "x^2"

$$ x^2 $$

## block-in-paragraph block "x"

para
$$
x
$$
para

## block-indented block "x"

   $$
x
   $$

## block-blank-inside text

$$
x

y
$$

## block-unclosed text

$$
x

## block-blank-content text

$$ $$

## fence fence "x^2"

```math
x^2
```

## fence-capital fence "x^2"

```Math
x^2
```

## fence-title fence "x^2"

```math title
x^2
```

## fence-tilde fence "x^2"

~~~math
x^2
~~~

## fence-blank code

```math

```

## fence-latex code

```latex
x^2
```

## fence-tex code

```tex
x^2
```

## fence-in-list code

- item

  ```math
  x^2
  ```

## fence-in-quote code

> ```math
> x^2
> ```

## block-in-list text

- item
  $$
  x
  $$

## block-in-list-lazy text

- item
$$
x
$$

## block-in-quote-lazy text

> quote
$$
x
$$

## error-brace inline "\frac{1}{" error "Missing closing brace."

$\frac{1}{$

## error-command inline "\foo" error "Unknown command \foo."

$\foo$

## dollars-touching text

$x$$y$

## price-before-formula inline "x^2"

costs $5 or $x^2$ here

## escaped-dollar-inside inline "a\$b"

$a\$b$

## escaped-backslash text

\\$x$

## letter-after-close text

$a$b

## cjk-spaced inline "x"

中文 $x$ 中文

## cjk-touching inline "x"

中$x$文

## cjk-sentence inline "x"

设$x$为实数

## fullwidth-punctuation inline "x"

，$x$。

## accented-letter-touching inline "x"

é$x$

## emoji-touching inline "x"

😀$x$😀

## emoji-spaced inline "y"

😀 $y$ 😀

## inside-emphasis inline "x"

foo*$x$*bar

## inside-highlight inline "x"

==a $x$ b==

## after-footnote inline "x"

[^1] $x$

## after-url inline "x"

see https://e.com/$x$ here

## callout-title inline "x"

> [!NOTE] Title $x$
> body

## inside-link inline "x"

[see $x$ here](u)

## link-across text

[a $x](u) b$

## two-formulas inline "a" inline "b"

$a$ and $b$

## block-then-rule block "x"

$$
x
$$
---

## block-then-setext block "x"

$$
x
$$
===

## block-under-table block "x"

| a |
| - |
| b |
$$
x
$$

## block-content-fence block "```" inline "y"

$$
```
$$
after $y$

## block-content-dash block "- a"

$$
- a
$$

## block-content-indented block "x"

$$
    x
$$

## block-then-indented block "x"

$$
x
$$
    $x$

## table-cell inline "a|b"

| h |
| - |
| $a\|b$ |

## image-alt text

![$x$](a.png)

## block-then-inline block "x" inline "y"

$$
x
$$
and $y$

## oscillating-reference-definition text

[osc]: $x y$

See [osc].

## oscillating-link-destination text

[t](é$x($)

## reference-shortcut-label text

[$p$]

[$p$]: https://example.com/p

## reference-collapsed-label text

[$q$][]

[$q$]: https://example.com/q

## reference-full-text inline "s"

[$s$][full-ref]

[full-ref]: https://example.com/s

## triple-dollar-opener inline-display "x"

$$$x$$

## block-over-setext-underline block "x"

$$x$$
===
