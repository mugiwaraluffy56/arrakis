# Security

Arrakis carries your sketches and screenshots between your iPad and Mac, and gives a coding agent read access to them, so security reports are taken seriously.

## Reporting a vulnerability

Please report privately through [GitHub's private vulnerability reporting](https://github.com/mugiwaraluffy56/arrakis/security/advisories/new). Do not open a public issue.

Include what you found, how to reproduce it, and what an attacker could do with it. You will get a reply within a week. Once a fix ships, you are credited in the release notes unless you would rather not be.

## What is in scope

- The iPad ↔ Mac link: pairing, the TLS pre-shared key, message handling (`Sources/ArrakisTransport`, `ArrakisHost`, `ArrakisClient`).
- The MCP server and its tools, including anything that reads or writes outside `~/Library/Application Support/Arrakis`.
- Storage of the pairing key in the Keychain.
- The install and uninstall scripts.

The threat model is in [docs/security.md](docs/security.md). Arrakis is designed for one trusted user on a local network; attacks that need someone already running code as you on your Mac are out of scope.

## Supported versions

Only the latest release and `main` get security fixes.
