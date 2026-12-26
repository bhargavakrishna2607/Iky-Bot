# Troubleshooting

## Reminders Didn't Fire While Screen Was Locked
1. Open **Settings → Notifications & Reminders** and expand the health card:
   - Ensure **Notifications**, **Exact Reminders**, **Alarm Volume**, and **Unrestricted Battery** show green/ready.
   - Use **Test spoken reminder** to confirm audio playback end-to-end.
2. On OEM phones (Xiaomi/HyperOS, Oppo/Realme, Vivo, OnePlus, Samsung), set **Iky** to **Unrestricted** battery usage and enable **Autostart** where available.
3. Note: swiping an app from Recents keeps exact alarms scheduled, whereas **Force Stop** in Android Settings cancels pending OS alarms until you reopen Iky.
4. Tap **Settings → Updates & About → Version** **7 times** to inspect **Scheduled alarms**, **Fire log**, and **Task audit**.

## Reminders Notify Without Voice
- Check that your ElevenLabs key is connected (**Settings → Connections**), **Read my updates aloud** is ON, and **Alarm / Media volume** is not muted (check Do Not Disturb settings).
- Check the compact **Last reminder** status line in **Settings → Notifications & Reminders** for the exact reason.

## Gemini Errors (400 / 403 / 429)
- **403 / `API_KEY_ANDROID_APP_BLOCKED`**: In Google Cloud Console, either remove restrictive app rules or verify your package name (`com.bhargava.iky`) and release SHA-1 match.
- **429**: Your free Gemini daily quota is exhausted for now and resets automatically. Wait or use a key from a billed project.
- Use **Check connection** inside **Settings → Connections** for live latency and status diagnostics.

## Email Connection Issues
- For Gmail, enable **2-Step Verification** first, generate a 16-letter **App Password**, and paste it into **Settings → Connections** (spaces are ignored automatically).
- For non-Gmail accounts, choose **Other email provider** and confirm IMAP/SMTP host, port, and SSL settings.

## Calendar Shows "Permission Needed"
- Tap **Allow** in **Settings → Connections → Calendar**.
- If denied twice, Android hides the permission prompt — tap **Open Settings** to grant Calendar permission manually, then return to Iky (status refreshes automatically).

## Inspecting Diagnostics Safely
Tap **Settings → Updates & About → Version** **7 times** to open Diagnostics (startup timeline, frame p50/p90/p99 performance report, upgrade check, update-check trace, raw feedback preview, and **Replay intro**). All logs pass through `SafeLogger` redaction.
