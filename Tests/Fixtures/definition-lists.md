# Definition-list corpus

Fixture for definition lists, shared by the Core tests (`DefinitionListTests`) and the app tests. Every `##` heading is one row: `## <id> <expected>`, then the Markdown under test up to the next heading. `<expected>` is `plain` (no definition list) or `dl <terms>:<definitions>`, the number of terms and definitions the row holds. Text outside the rows is no definition list.

## apple dl 1:1

Apple
: A fruit

## no-space plain

Term
:no space

## several-terms dl 2:1

Apple
Pear
: Fruit

## several-definitions dl 1:2

Apple
: A fruit
: A company

## continuation dl 1:1

Apple
: A fruit
  that is red

## lazy dl 1:1

Apple
: A fruit
that is red

## tab dl 1:1

Apple
:	A fruit

## four-spaces dl 1:1

Apple
:    A fruit

## five-spaces plain

Apple
:     A fruit

## indent-3 dl 1:1

Apple
   : A fruit

## indent-4 plain

Apple
    : A fruit

## alone plain

: x

## double-colon plain

Term
:: x

## emoji-line plain

:smile: hi

## a-colon-b plain

a: b

## escaped plain

Term
\: x

## emphasis-across plain

Term
: *em
: x*

## setext plain

Term
: def
===

## table plain

| a | b |
| --- | --- |
| : x | y |

## quote dl 1:1

> Apple
> : A fruit

## list dl 1:1

- Apple
  : A fruit

## callout-second dl 1:1

> [!NOTE] Title
> body
>
> Apple
> : A fruit

## callout-first plain

> [!NOTE]
> : not a definition

## two-groups dl 2:2

Apple
: A fruit

Pear
: Another fruit

## term-across-lines dl 1:1

*Apple
pie*
: A dessert

## inline-definition dl 1:1

Apple
: A **red** fruit with `code`

## emoji-definition dl 1:1

Party
: :tada: time
