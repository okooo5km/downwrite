# Highlighting demo

Every supported language once, then code inside containers and the blocks that stay plain.

## C family

```swift
// A Swift comment
@MainActor func greet(_ name: String) -> String {
    let count = 42
    return "Hello, \(name)" + String(count)
}
```

```objc
#import <Foundation/Foundation.h>
@interface Greeter : NSObject
- (NSString *)greet:(NSString *)name; // say hello
@end
```

```c
#include <stdio.h>
int main(void) {
    printf("%d\n", 0x2A); /* answer */
    return 0;
}
```

```cpp
template <typename T> T twice(T x) { return x * 2; }
auto raw = R"(no \escapes)";
```

```java
@Override
public String toString() { return "Point(" + x + ")"; }
```

```kotlin
data class Point(val x: Int, val y: Int)
fun main() = println("""multi""")
```

```go
package main
func main() { fmt.Println(`raw`, 3.14) }
```

```rust
fn longest<'a>(a: &'a str) -> &'a str { a } // lifetimes
let r = r#"raw "quoted""#;
```

```javascript
const re = /^\d+$/;
function check(s) { return re.test(s) ? true : null; }
```

```typescript
interface User { name: string; age: number }
const u: User = { name: "Ada", age: 36 };
```

```php
<?php
function hello($name) { return "Hi $name"; } // greet
?>
```

## Scripts

```python
@dataclass
class Point:
    def norm(self) -> float:
        return (self.x ** 2) ** 0.5  # length
```

```ruby
def greet(name) = puts "Hello #{name}" # say it
:symbol
```

```bash
# a comment
export NAME="world"
echo "Hello $NAME" && exit 0
```

## Data and markup

```json
{ "name": "downwrite", "version": 1, "dark": true, "tags": null }
```

```yaml
name: downwrite # the app
version: 1
enabled: true
```

```toml
[package]
name = "downwrite"
year = 2026
```

```html
<!DOCTYPE html>
<p class="lead">Hello &amp; welcome</p> <!-- note -->
```

```xml
<?xml version="1.0"?>
<item id="1"><![CDATA[raw]]></item>
```

```css
.card > h1 { color: #333; margin: 4px; } /* title */
@media print { body { font-size: 11pt; } }
```

```sql
SELECT name, count(*) FROM users WHERE id = 'a''b' -- the users
```

```markdown
# A heading with `code` and **bold**
> a quote line
```

```diff
@@ -1,2 +1,2 @@
-old line
+new line
```

## Containers

> ```swift
> let quoted = "in a quote" // comment
> ```

> > ```python
> > nested = True  # deeper
> > ```

- A list item with code:

  ```js
  const listed = 1; // in a list
  ```

>	```swift
>	let tabbed = 1
>	```

## Plain blocks

```zz
let unknown = "no colours"
```

```
let none = "no language"
```

    let indented = "indented code"

```mermaid
graph TD
  A --> B
```

The last paragraph.
