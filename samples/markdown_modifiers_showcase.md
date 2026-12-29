---
title: VimMD Markdown Showcase
author: VimMD
tags: [markdown, syntax, preview, stress-test]
purpose: Visual stress-test fixture covering all supported Markdown modifiers and edge cases
---

<!-- Stress-test fixture for manual visual & rendering verification of Markdown modifiers
     (YAML frontmatter, H1-H6, bold/italic/code/strikethrough/links, nested lists,
     blockquotes, horizontal rules, tables, and fenced code blocks). -->

# Heading 1 with *Italic*
## Heading 2: Inline Styles
### Heading 3: Lists & Nesting
#### Heading 4: Quotes & Rules
##### Heading 5: Tables
###### Heading 6: Code Blocks

Regular text with **bold asterisks**, __bold underscores__, *italic asterisks*, and _italic underscores_.
Inline `code span`, ~~strikethrough~~, and a [VimMD link](https://example.com) complete the inline set.

- Dash item
  - Nested dash item with **bold** and `code`
* Asterisk item with *italic*
+ Plus item with ~~deprecated~~ and [docs](https://example.com/docs)

1. First ordered item (dot delimiter)
2) Second ordered item (paren delimiter)
  10. Nested double-digit ordered item with _underscore italic_

> Single blockquote line
> *Italic quote* with **bold**, `code`, and ~~strikethrough~~
>> Compact nested blockquote
> > Spaced nested blockquote

---
***
___
- - -
* * *

| Modifier | Syntax | Example |
| --- | --- | --- |
| Bold | **x** / __x__ | Strong text |
| Italic | *x* / _x_ | Emphasis |
| Code | `x` | Inline monospace |
| Strike | ~~x~~ | Removed text |
| Link | [t](url) | Reference link |

```swift
struct Greeting {
    let message = "Hello, VimMD!"
    // Inside a fenced block: **not bold**, *not italic*, --- not a rule
}
```

- **bold** and *italic* and `code` and ~~old~~ and [link](https://example.com)
> __bold underscore__ with _italic underscore_ and [reference](https://example.com/ref)
