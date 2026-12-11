# API requests

Feature branches never change the public API of EngineKit, BrowserCore or
AppShell's registries. When a feature needs one, it files a request here as
`<phase-slug>.md` (one file per phase, append to it), and the owning phase or
the maintainer implements it on its own branch.

Template:

```markdown
## <short title>

- Module: EngineKit | BrowserCore | AppShell | DesignSystem
- Needed by: <phase slug>, <what for, one or two sentences>
- Proposed API:

  ```swift
  // signature(s)
  ```

- Workaround in place: <what the feature does until this lands>
- Status: open | accepted | done (<commit>) | declined (<why>)
```
