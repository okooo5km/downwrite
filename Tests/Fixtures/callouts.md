# Callout corpus

Fixture for GitHub-style callouts (DW-006), shared by the Core tests (`CalloutTests`), the editor tests, the real-app step and the `gh api markdown` cross-check. Every `##` heading is one row: `## <id> <expected>`, then the Markdown under test up to the next heading. `<expected>` is `plain` (not a callout), `callout <kind>`, or `callout <kind> "<title>"`. Two spec rows cannot sit in a shared document, because a reference definition (`[!note]: https://x`, or `[!NOTE]: x` in a quote) turns every marker in the file into a link; they are literals in `CalloutTests`.

## note-upper callout note

> [!NOTE]
> body

## note-lower callout note

> [!note]
> body

## note-mixed callout note

> [!Note]
> body

## tip callout tip

> [!TIP]
> body

## important callout important

> [!IMPORTANT]
> body

## warning callout warning

> [!WARNING]
> body

## warning-mixed callout warning

> [!wArNiNg]
> body

## caution callout caution

> [!CAUTION]
> body

## no-space callout note

>[!NOTE]
>body

## two-spaces callout note

>  [!NOTE]
> body

## four-spaces callout note

>    [!NOTE]
> body

## five-spaces plain

>     [!NOTE]
> body

## tab-after-quote callout note

>	[!NOTE]
>	body

## indent-three callout note

   > [!NOTE]
   > body

## trailing-spaces callout note

> [!NOTE]  
> body

## trailing-tab callout note

> [!NOTE]	
> body

## blank-line callout note

> [!NOTE]
>
> body

## lazy callout note

> [!NOTE]
body

## list callout note

> [!NOTE]
> - one
> - two

## fence callout note

> [!NOTE]
> ```
> code
> ```

## heading-body callout note

> [!NOTE]
> # Heading

## second-marker callout note

> [!NOTE]
> [!TIP]
> body

## blank-first callout note

>
> [!NOTE]
> body

## after-quote callout note

> plain quote

> [!NOTE]
> body

## table callout note

> [!NOTE]
> | a | b |
> |---|---|
> | 1 | 2 |

## table-after-text callout note

> [!NOTE]
> intro
> | a | b |
> |---|---|
> | 1 | 2 |

## table-blank-first callout note

>
> [!NOTE]
> | a | b |
> |---|---|
> | 1 | 2 |

## title callout note "My title"

> [!NOTE] My title
> body

## title-only callout warning "Data loss"

> [!WARNING] Data loss

## title-tab callout tip "Tab title"

> [!TIP]	Tab title
> body

## title-trailing callout note "My title"

> [!NOTE] My title   
> body

## title-inline callout important "**Bold** and `code`"

> [!IMPORTANT] **Bold** and `code`
> body

## title-link callout note "See [docs](https://example.com)"

> [!NOTE] See [docs](https://example.com)
> body

## title-marker callout caution "Use [!TIP] here"

> [!CAUTION] Use [!TIP] here
> body

## title-unicode callout note "Héllo 😀 wörld"

> [!NOTE] Héllo 😀 wörld
> body

## title-table callout note "with a title"

> [!NOTE] with a title
> | a | b |
> |---|---|

## alone plain

> [!NOTE]

## alone-empty-lines plain

> [!NOTE]
>
>

## alone-trailing-spaces plain

> [!NOTE]   

## alone-blank-text plain

> [!NOTE]
>   

## unknown plain

> [!FOO]
> body

## plus callout note

> [!NOTE]+
> body

## minus callout note

> [!NOTE]-
> body

## space-inside plain

> [! NOTE]
> body

## no-bang plain

> [NOTE]
> body

## unclosed plain

> [!NOTE
> body

## glued plain

> [!NOTE]x
> body

## bold plain

> **[!NOTE]**
> body

## text-first plain

> hello
> [!NOTE]
> body

## after-paragraph plain

> intro
>
> [!NOTE]
> body

## in-list plain

- item
  > [!NOTE]
  > body

## nested plain

> > [!NOTE]
> > body

## backslash plain

> [!NOTE]\
> body

## setext plain

> [!NOTE]
> ---

## type-abstract callout abstract

> [!ABSTRACT]
> body

## type-info callout info

> [!INFO]
> body

## type-todo callout todo

> [!TODO]
> body

## type-success callout success

> [!SUCCESS]
> body

## type-question callout question

> [!QUESTION]
> body

## type-failure callout failure

> [!FAILURE]
> body

## type-danger callout danger

> [!DANGER]
> body

## type-bug callout bug

> [!BUG]
> body

## type-example callout example

> [!EXAMPLE]
> body

## type-quote callout quote

> [!QUOTE]
> body

## alias-hint callout tip

> [!hint]
> body

## alias-attention callout warning

> [!attention]
> body

## alias-summary callout abstract

> [!summary]
> body

## alias-tldr callout abstract

> [!tldr]
> body

## alias-check callout success

> [!check]
> body

## alias-done callout success

> [!done]
> body

## alias-help callout question

> [!help]
> body

## alias-faq callout question

> [!faq]
> body

## alias-fail callout failure

> [!fail]
> body

## alias-missing callout failure

> [!missing]
> body

## alias-error callout danger

> [!error]
> body

## alias-cite callout quote

> [!cite]
> body

## alias-mixed-case callout question

> [!FaQ]
> body

## fold-title callout question "Why?"

> [!faq]- Why?
> body

## fold-plus-title callout note "Open"

> [!NOTE]+ Open
> body

## fold-title-only callout tip "Short"

> [!TIP]- Short

## fold-glued plain

> [!NOTE]+x
> body

## fold-colon plain

> [!NOTE]-:
> body

## fold-twice plain

> [!NOTE]+-
> body

## fold-alone plain

> [!NOTE]-

## unknown-obsidian-like plain

> [!NOTES]
> body
