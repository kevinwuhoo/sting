---
title: Known limits
description: Where Markdown Editor slows down or behaves unexpectedly.
---

- **Very long lines:** typing gets slow inside a single line longer than about 100 KB, such as minified JSON or an inline image.
- **Very large blocks:** a single huge block, such as a 1 MB table, can take a second or more to refresh in the preview. Typing stays fast.
- **Very large previews:** if a document expands to about 40 MB of HTML, the preview is cut short and says so. Your text is not affected.
- **Text hidden as frontmatter:** if a file starts with `---` and has another `---` within 500 lines, the preview treats everything between them as frontmatter and hides it. To avoid this, put a blank line after the first `---`.
