# CSV/TSV corpus

Fixture for CSV and TSV fences, shared by the Core tests (`DataTableTests`) and the app's real-app step. Every `##` heading is one row: `## <id> <expected>`, then the Markdown under test up to the next heading. `<expected>` is `code` (an ordinary code block) or `table <rows>x<columns>`, the size of the data table, header row included. Rows cannot hold CRLF; `DataTableTests` covers it with literals.

## basic table 2x2

```csv
a,b
1,"x,y"
```

## quoted-quote table 2x2

```csv
a,b
"say ""hi""",2
```

## newline-in-quotes table 2x2

```csv
a,b
"line one
line two",2
```

## text-after-quote table 1x2

```csv
"a"b,c
```

## quote-mid-field table 1x2

```csv
a"b,c
```

## tsv table 2x2

```tsv
a	b
"x"	y,z
```

## csv-upper table 2x2

```CSV
a,b
1,2
```

## tsv-mixed-case table 2x2

```Tsv
a	b
1	2
```

## info-with-attributes table 2x2

```csv title="people"
a,b
1,2
```

## info-with-brace table 2x2

```csv{.wide}
a,b
1,2
```

## tilde-fence table 2x2

~~~csv
a,b
1,2
~~~

## ragged table 3x3

```csv
a,b,c
1
1,2
```

## wider-body table 2x3

```csv
a
1,2,3
```

## trailing-empty-lines table 2x2

```csv
a,b
1,2


```

## inner-empty-line table 3x1

```csv
a

b
```

## header-only table 1x2

```csv
a,b
```

## one-cell table 1x1

```csv
x
```

## quoted-empty-row table 2x1

```csv
a
""
```

## unterminated-quote table 2x2

```csv
a,b
"open,2
3,4
```

## html-cells table 2x2

```csv
<script>alert(1)</script>,b
<b>x</b>,&amp;
```

## markdown-cells table 2x2

```csv
**bold**,`code`
:tada:,[x](y)
```

## in-quote table 2x2

> ```csv
> a,b
> 1,2
> ```

## in-list table 2x2

- item

  ```csv
  a,b
  1,2
  ```

## blank-body code

```csv
   

```

## empty-fence code

```csv
```

## other-language code

```csvx
a,b
```

## text-language code

```text
a,b
```

## no-language code

```
a,b
```

## indented-code code

    a,b
    1,2

## mermaid-untouched code

```mermaid
graph TD
  A --> B
```

## unclosed-fence table 2x2

```csv
a,b
1,2
