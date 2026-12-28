---
title: Updates
description: How Sting finds and installs new versions, and how to turn that off.
---

A released copy of Sting checks for a new version about once a day. When there is one, it shows you and asks before installing it.

- **Check now:** choose **Sting > Check for Updates…**.
- **Stop the daily checks:** choose **Sting > Check for Updates Automatically** to remove its checkmark. You can still check yourself.

To check, Sting downloads a small file from GitHub, where the updates are too. Nothing about you or your documents is sent. Every update is signed, and Sting refuses one that isn't.

## If you built Sting yourself

An app made with `scripts/build-app.sh` has neither menu item and never looks for updates, so your build isn't replaced. To get a newer version, download the code again and rebuild.
