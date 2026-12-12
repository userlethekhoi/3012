# ChatGPT / Codex account in AI Chat

3012 supports the official Codex App Server device-code sign-in. An API key is not required for this connection. Model availability and usage limits come from your ChatGPT account and workspace policy; a subscription does not grant unlimited API usage.

## Connect

1. Connect 3012 to your trusted Linux VPS using SSH. Use a dedicated SSH user. Linux x64/arm64, Python 3.10+, outbound HTTPS and at least 1 GiB free disk are required.
2. Open AI Chat → `/config` → **ChatGPT / Codex account**.
3. Select **Set up runtime**. This downloads the unmodified official Codex 0.177.3 Linux package from OpenAI's npm distribution and verifies its pinned SHA512. The runtime occupies approximately 420 MB after extraction. No root, Node or npm installation is needed.
4. Select **Refresh account** to check installation progress. Downloads continue on the VPS if SSH disconnects.
5. Select **Sign in with ChatGPT**, copy the device code and open the OpenAI sign-in link. Enter the code on that page, then return to 3012. If device-code authentication is disabled, enable it in ChatGPT Security or contact the workspace administrator.
6. After the account appears, select **Use in AI Chat**. 3012 loads the account's actual model catalog and selects the Codex default. Choose another available model in the profile editor or through `/model`.
7. Send messages in AI Chat. Codex responses include proposed file changes, reviewed through 3012's existing Accept/Reject and checkpoint workflow.

## Where data runs

The official Codex process runs on the chosen VPS. Account credentials and refresh tokens stay in its private `CODEX_HOME`; 3012 receives account email/plan metadata, model names and chat responses. It never asks for a ChatGPT password or imports subscription tokens as API keys. Project context, conversation and attached images travel through this VPS to OpenAI. Trust the VPS and its administrators accordingly.

Each app installation uses a private directory under `~/.local/share/3012-codex/`, isolated from an existing Codex installation. The bridge uses a private Unix socket and SSH/SFTP, with no public listening port. Connections are bound to the selected SSH profile, hostname, port and username. Reconnect to that VPS to use the profile again. **Sign out** signs out this bridge, not Safari or other devices.

This first account integration is AI Chat: the model receives supplied project context and proposes edits. Its ephemeral sessions disable shell, write, browser and external tools. The separate VPS Agent/test feature still uses its own API configuration; selecting a subscription account does not turn on unattended shell access.

The chat sends bounded project context and the most recent 12 conversation turns, with up to four JPEG attachments. Responses are limited to 64 KiB and 20 minutes. Cancel stops the remote turn. Pending jobs are not automatically resubmitted after a bridge restart or network failure; native chat history remains on the phone. Automatic recovery of an interrupted account-chat stream is not yet exposed in the UI. Installation and account status can be refreshed after reconnecting.

## Verification scope

The bridge has regression coverage for device sign-in/cancel/logout, account metadata filtering, model discovery, Unicode streaming, duplicate-request prevention, declined tool approvals, cancellation, quota errors and restart handling. The pinned official runtime has also been checked against initialization, unauthenticated account reads and device-code start/cancel. Completing sign-in and chatting with a real subscription on a signed iPhone still requires device/account testing.

Official references: [Codex authentication](https://developers.openai.com/codex/auth), [Codex App Server](https://developers.openai.com/codex/app-server).
