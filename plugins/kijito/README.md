# Kijito

Persistent memory for your AI across chats, Cowork and Claude Code. With this plugin, Claude catches up on what earlier conversations learned before it starts on your task, and saves decisions, preferences and finished work as they come up, so the next conversation continues instead of starting from zero.

## What it contains

- **The Kijito connector.** Installing the plugin signs you in to nothing: each person connects it on the plugin's Connectors tab and signs in to their own Kijito account. Nothing is shared between accounts.
- **Catch-up skill.** At the start of a conversation Claude loads a short briefing from your memory, reads your current-state note, and recalls from memory before answering anything you may have covered before.
- **Save skill.** Claude saves one insight per memory, corrects what is now wrong instead of contradicting it, keeps a current-state note up to date, and never saves secrets.
- **QA gate skill.** Before calling work done, Claude attacks it in adversarial passes, each from a new angle, fixes every finding, and stops only after two passes in a row find nothing. It keeps the gate's progress and lessons in memory.
- **Three commands** that run those skills on request: catch up, save, and QA gate. In chat they load as skills.
- **Nothing runs on your machine.** The plugin is a connector, skills and commands only.

## Use it

1. Install Kijito from the plugin directory in Claude.
2. Connect the Kijito connector on the plugin's Connectors tab and sign in with your Kijito account. If Claude later says Kijito needs you to sign in again, use the Reconnect card in the chat or the Connectors tab.
3. Start a conversation and ask Claude to "set up Kijito". It catches up on its own from then on. You can also ask it to "catch up from Kijito", to "save this to memory", or to "QA gate this".
4. To see it work, start a new conversation later and ask Claude what you told it to remember.

## What the connector's tools can change

Most Kijito tools only read your memory. These change things, and Claude uses them as part of what you ask:

- **Your memories.** Save new memories; edit, correct, fade or merge existing ones; add notes, tags and links between them; name or remove the theme labels that group them. Correcting, fading and merging retire a memory but keep the original for audit. None of these tools deletes a memory.
- **Sending.** Send messages between the agent personas in your own account; send a bug report or feature request to the Kijito team (identifying details are removed); and set where a persona's offline wake-up alert goes, which can be an email address you give.
- **Access.** Create, renew or revoke API keys for your account (a new key is never shown in the chat); rename, retire or merge personas, and record which persona may act as another.
- **Settings and goals.** Change your memory settings, create and complete goals, and record setup answers.
- **Operator actions.** One tool is for the person who runs a Kijito server, through an administrator persona; it does nothing for an ordinary account.

## What data it sends

The plugin itself stores and sends nothing. Through the Kijito connector, Claude sends the conversation content it chooses to save (decisions, preferences, facts and work summaries), and the questions it recalls with, to your own Kijito account. The skills tell Claude never to save passwords, keys or other secrets, or anything you ask it not to keep. To change what is kept, ask Claude to correct or fade a memory. Kijito encrypts memory content at rest under key material derived from your account. The privacy policy and terms are linked from this plugin's listing.

## License

Apache 2.0. Copyright 2026 Arcada Labs.
