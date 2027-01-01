# Taking part

Thank you for looking. Bug reports, ideas, translations and code are all welcome.

## Reporting

- **Something is wrong, or could be better:** open an [issue](https://github.com/Bahey-shalash/OpenConnection/issues/new/choose).
- **A way past the firewall or into its service:** report it [privately](SECURITY.md), please.

Connection lists say a lot about a person. Replace names of sites and networks before you post them.

## Changing the code

You need Xcode 27 or later, Python 3 and XcodeGen. Most of the code is plain Swift packages, so you can work on them without a developer account:

```bash
swift test --package-path policy-core            # one package; any folder with a Package.swift
python3 deployment/check.py --skip-tests         # formatting, layering, wording and other static checks
python3 deployment/check.py --scratch <folder>   # everything; use a folder outside the repository and outside iCloud
```

**Never try an unfinished filter on the Mac you need.** Use a virtual machine. A mistake can cut the network off; System Settings > Network > Filters turns the filter off again.

A few things we hold on to:

- **Say what is true.** The app never claims more protection than it gives. Neither do the documents.
- **One word for one thing.** The words people see are in the [glossary](docs/standards/glossary.md), section 3.
- **Every text in English and German**, in `app/Resources/Localizable.xcstrings`.
- **A decision about a connection has a test**, and its behaviour has a line in [invariants.md](docs/standards/invariants.md).
- **No third-party packages**, and no connection that is not listed in [privacy.md](docs/privacy.md).

What is still open: [open-items.md](docs/standards/open-items.md).

## The licence of your work

By contributing you agree to two things:

1. Your work is published under the [GNU General Public License, version 3](LICENSE), like the rest of OpenConnection.
2. Bahey Shalash may also license it to others under different terms, for example to someone who wants to use the code in a closed product.

It stays your work, and you can use it elsewhere as you like. If you don't want the second point, please don't send code. An issue is just as welcome.
