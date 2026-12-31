---
title: Field notes
author: Ana Lima
tags: [notes, reading, "quiet design"]
draft: false
---

# Field notes from a quiet reader

A page should get out of the way. This one shows **bold**, *slanted*, ***both***, ~~struck~~, ==marked== and ++added++
words, `inline code`, H~2~O and x^2^, a [link to a page](https://example.com/page "A title"), a bare address like
https://example.com/bare and a note[^first]. Press <kbd>⌘</kbd> + <kbd>S</kbd> to save. :coffee:

[TOC]

## Lists

- Apples, which keep for a long time in a cool room when they do not touch each other, so wrap each one in paper
- Pears
  - green
  - yellow
    - and one more level
- Plums

1. Open the file
2. Read it
   1. slowly
   2. twice
3. Close it

- [ ] Water the plants
- [x] Send the **letter**
- [ ] Call back

* A loose item

* Another one, with a second paragraph.

  It belongs to the item above.

1. Install it:

   ```sh
   npm ci --ignore-scripts
   ```

2. Then run it.

### Quotes and alerts

> The best interface is the one you stop noticing.
> It takes a while to get there.
>
> > And longer to stay there.

> [!NOTE]
> Useful to know, even when skimming.

> [!TIP]
> Do it *better*.

> [!IMPORTANT]
> Needed to get there.

> [!WARNING]
> Be careful with this.

> [!CAUTION]
> This can go wrong.

## Code

```js
// Counts the words of a text.
export function countWords(text, { locale = "en" } = {}) {
  const words = new Intl.Segmenter(locale, { granularity: "word" });
  return [...words.segment(text)].filter((part) => part.isWordLike).length; // a line that is much too long to fit in there
}
```

```python
class Reader:
    """Reads one file."""
    def __init__(self, path: str, limit: int = 10) -> None:
        self.path = path or "none"
```

    indented code

## Tables

| Name | Left | Middle | Right |
|------|:-----|:------:|------:|
| *a*  | b    | c      | 1.00  |
| `\|` | x \| y | z    | 12.50 |

| A wide table | with many columns | that has to scroll | in its own box | because it | does not fit | in the column | at all |
|---|---|---|---|---|---|---|---|
| one | two | three | four | five | six | seven | eight |

---

## Everything else

Term
: What it means.
: Another meaning, which is longer and goes on until it has to be broken into a second line of text, as here.

<details open>
<summary>More to read</summary>

Inside, with **Markdown**.

- a list
- of two

</details>

<details>
<summary>Closed</summary>

Hidden.

</details>

<p align="center">Centered HTML</p>

HTML is explained when the pointer rests on it.

*[HTML]: Hyper Text Markup Language

![A picture that is not loaded](pictures/cat.png)

#### Fourth level

Text under it.

##### Fifth level

Text under it.

###### Sixth level

A last line[^second].

[^first]: The first note, with `code` in it.

[^second]: The second note.
