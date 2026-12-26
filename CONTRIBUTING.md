# Contributing

```sh
clack check .
clack test .
clack build --release .
```

- Add a `#[test]` with each behavior change. Tests must not use the network.
- Every `extern "C"` declaration carries `#[axiom]`.
- Never turn off TLS verification.
- No personal names, private paths or credentials in code, docs or fixtures.
- Update the docs and `CHANGELOG.md` in the same change.

Contributions are licensed under Apache-2.0.
