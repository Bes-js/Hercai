# Security Policy

## Reporting a Vulnerability

Hercai operates with elevated macOS permissions (Accessibility, Screen Recording, Microphone, and Automation). We take security and user privacy seriously.

If you discover a security vulnerability — such as unintended data exfiltration, Privacy Shield bypass, unsafe command execution, or permission escalation — **please do not open a public GitHub issue**.

Instead, please report it privately using [GitHub Security Advisories](https://github.com/Bes-js/Hercai/security/advisories/new) ("Report a vulnerability" under the repository's **Security** tab), including:
- A clear description of the vulnerability and its impact.
- Steps to reproduce or a minimal proof of concept.
- Affected macOS version and Hercai version/commit.

We will acknowledge receipt promptly and work on a fix before public disclosure.

## Built-in Security Controls
- **Privacy Shield Blacklist:** Sensitive applications (1Password, Bitwarden, Apple Passwords, Keychain Access, and user-defined apps) are excluded from Accessibility reads, OCR, DOM inspection, and screenshots.
- **Permission Modes:** Users can choose *Request Review* (explicit click-to-approve UI), *Auto* (approval required for high-risk actions), or *Turbo*.
- **Emergency Stop & Physical Takeover:** Pressing `ESC` immediately cancels all running actions and subprocesses; moving the physical mouse pauses automation when *Instant Mouse Takeover* is enabled.
