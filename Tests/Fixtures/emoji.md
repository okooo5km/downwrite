# Emoji corpus

Fixture for `:shortcode:` emoji, shared by the Core tests (`EmojiTests`) and the app tests. Every `##` heading is one row: `## <id> <expected>`, then the Markdown under test up to the next heading. `<expected>` is `literal` (no shortcode becomes an emoji) or `emoji <chars>`, the emoji the row shows, in order, with nothing between them. Text outside the rows holds no shortcode.

## party emoji 🎉

Party :tada:

## two emoji 🎉🎉

:tada: and :tada:

## adjacent emoji 😄😄

:smile::smile:

## plus-one emoji 👍👎

Votes :+1: and :-1:

## check-mark emoji ✅

Done :white_check_mark:

## line-alone emoji 🎉

:tada:

## punctuation-around emoji 🎉🎉

(:tada:), ":tada:".

## non-bmp-neighbours emoji 😄

😀:smile:😀

## cjk-neighbours emoji 😄

中文:smile:中文

## escaped literal

\:smile:

## double-backslash emoji 😄

\\:smile:

## triple-backslash literal

\\\:smile:

## letters-around literal

foo:smile:bar

## letter-before literal

a:smile:

## letter-after literal

:smile:a

## digit-after literal

:smile:1

## clock literal

at 10:30:45

## abc literal

a:b:c

## unknown literal

:not_a_name:

## upper-case literal

:SMILE: and :Smile:

## empty-name literal

:: and ::: here

## space-inside literal

: smile: and :smile :

## too-long literal

:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa:

## code-span literal

`:tada:`

## code-span-neighbour emoji 🎉

`x`:tada:

## fence literal

```
:tada:
```

## indented-code literal

    :tada:

## inline-html literal

<span title=":tada:">x</span>

## inline-html-content emoji 🎉

<b>:tada:</b>

## html-block literal

<div>
:tada:
</div>

## link-destination literal

[x](https://example.com/:tada:)

## link-title literal

[x](https://example.com "a :tada: title")

## link-text emoji 🎉

[party :tada:](https://example.com)

## image-alt emoji 🎉

![a :tada: b](pic.png)

## autolink literal

<https://example.com/:tada:/x>

## autolink-other-scheme literal

<ftp://example.com/:tada:/x>

## autolink-mailto literal

<mailto:a+:tada:@example.com>

## bare-url literal

https://example.com/:tada:/x

## bare-url-then-text emoji 🎉

see https://example.com :tada:

## emphasis emoji 🎉

*party :tada: time*

## strong emoji 🎉

**:tada:**

## heading emoji 🎉

### Party :tada:

## quote emoji 🎉

> Party :tada:

## list emoji 🎉✅

- one :tada:
- [ ] two :white_check_mark:

## callout-title emoji 🎉

> [!NOTE] Party :tada:
> body

## table-cell emoji 🎉

| a | b |
| --- | --- |
| :tada: | x |

## highlight emoji 🎉

==party :tada:==

## strike emoji 🎉

~~:tada:~~

## html-anchor-text emoji 🎉

x <a href="https://example.com/u">:tada:</a> y

## math-inline literal

$a :tada: b$

## math-block literal

$$
x :tada: y
$$

## math-then-text emoji 🎉

$x$ and :tada:
