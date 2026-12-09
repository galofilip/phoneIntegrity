# How to Fix Play Integrity on a Rooted Samsung Phone

This guide walks you through passing Google's **Play Integrity** checks (Basic, Device, and Strong) on a rooted phone so banking apps, Google Wallet, and other restricted apps work normally.

> **Important:**
> - **Stay up to date:** This guide is accurate as of its latest update. If more than 6 months have passed, double-check online or with an AI assistant to make sure Google has not changed how Play Integrity works.
> - **Magisk version:** This guide uses **Magisk v31.1**. Newer versions should also work, though updating Magisk after finishing this setup might cause trouble 

---

## Requirements

- **A Samsung phone**
> **Important:**
> this works perfectly on Samsung Galaxy A52 and i am trying to make this work on Galaxy A32(currently it only gets basic integrity on A32) but hopefully(as it should) it will work on other Samsung and other androids
- **Root access with Magisk v31.1:**
  - If your phone is not rooted yet, follow my [Samsung Rooting Guide](https://github.com/galofilip/samsungRooting). That guide installs Magisk v30.7—once finished, simply open the Magisk app and update it to **v31.1** (or the latest version).
  - If you already have an older version of Magisk installed, open the Magisk app and tap **Update** next to Magisk.
- **A Windows PC and a USB cable** (used in Step 4 to run an automatic setup script).

---

## Step 1: Download the Modules (On Your Phone)

Open each link below on your phone and download the exact `.zip` file listed:

1. **Zygisk Assistant** — [Download page](https://github.com/snake-4/Zygisk-Assistant/releases)
   - File: `Zygisk-Assistant-v2.1.4-1013f8a-release.zip`
2. **Play Integrity Fix [INJECT]** — [Download page](https://github.com/KOWX712/PlayIntegrityFix/releases)
   - File: `PlayIntegrityFix_v4.9-inject-s.zip`
3. **TrickyStore** — [Download page](https://github.com/5ec1cff/TrickyStore/releases)
   - File: `Tricky-Store-v1.4.1-245-72b2e84-release.zip`
4. **TrickyBox** — [Download page](https://github.com/GueRapii/TrickBox/releases)
   - File: `TrickyBox.zip`

### Optional Download (Only Needed for Troubleshooting)

5. **KsuWebUI Standalone** — [Releases page](https://github.com/KOWX712/KsuWebUIStandalone/releases)
   - File: `KsuWebUI-v1.0-59-release.apk`
   - *What it is:* A normal Android app (not a Magisk module) that opens a visual settings menu for Play Integrity Fix directly on your phone. You do **not** need this for normal setup—and skipping it helps keep root hidden from strict banking apps—so only download and install it if things fail and you want to troubleshoot on your phone without a PC.

> **Warning:** Only download these files for now. Do **not** open or install any of them yet.

---

## Step 2: Configure Magisk Settings

1. Open the **Magisk** app and tap the **Settings** gear icon in the tabs bar.
2. Turn **ON** **Zygisk**.
3. Make sure **Enforce DenyList** is turned **OFF**.
4. Tap **Configure DenyList**, then check the boxes next to your banking apps and any other apps that block rooted phones.
   - *Important: Do **not** select Google Play Services or Google Play Store.*
5. return to the **Magisk** app tap the **superuser** tab and allow **shell**.
6. Restart your phone.

---

## Step 3: Install the Core Modules

1. Open the **Magisk** app and go to the **Modules** tab at the bottom.
2. Tap **Install from storage** and flash these 4 files one by one:
   - `Zygisk-Assistant-v2.1.4-1013f8a-release.zip`
   - `PlayIntegrityFix_v4.9-inject-s.zip`
   - `Tricky-Store-v1.4.1-245-72b2e84-release.zip`
   - `TrickyBox.zip`
> **Note 1:** During installation of TrickyBox.zip, the screen will ask if you want to enable automatic updates using your volume buttons. Press **Volume Up (Yes)** to enable automatic 12-hour checks.\
> **Note 2:** If TrickyBox does not appear in your Magisk Modules list after restarting, that is normal.

3. Tap **Reboot** to restart your phone.

---

## Step 4: Run the Automatic Setup Script (On Your Windows PC)

> **Note:** The automatic script below is built for **Windows**. If you use Mac or Linux, you can ask an AI assistant to convert the `.ps1` script for your operating system.

1. On your phone, make sure **USB Debugging** is turned on:
   - Open **Settings → Developer options** and enable **USB debugging**.
2. Connect your phone to your Windows PC with a USB cable.
   - Check your phone's notifications—if it shows a USB notification, tap it and select **Transferring files** (or **File transfer**).
3. On your PC, go to the [phoneIntegrity Releases](https://github.com/galofilip/phoneIntegrity/releases) page and download both of these files(just press them):
   - `configModules.ps1`
   - `RunConfMod.bat`
4. Open the donwloads folder in Windows File Explorer and double-click on **`RunConfMod.bat`**.
5. Watch your phone screen and approve any permission popups that appear:
   - Tap **Allow** on the *Allow USB debugging?* prompt.
6. The script will automatically configure your modules, check for common mistakes, and fix them. Wait until it displays **`SUCCESS`**.

> **Warning:** If the script reports an error that it could not fix automatically, copy the error message shown in the window and search online or ask an AI assistant for help before continuing.

---

## Step 5: Enable Automatic Updates & Test
1. Wait about **30–60 seconds** after unlocking your phone, then open the **Google Play Store** and sign in to your Google account.

2. Search for and install **Play Integrity API Checker**.

3. Open **Play Integrity API Checker** and tap **CHECK** once.
   - If all three checks (**Basic**, **Device**, and **Strong**) turn green, your phone is passing Play Integrity.

---

## Troubleshooting (If All 3 Checks Are Not Green)

Public integrity keys and device fingerprints expire every few weeks. If one or more checks fail now or stop working in the future, try these steps in order:

1. **Refresh the keybox:**
   - Open **Magisk → Modules**, find **TrickyBox** (if listed), and tap its **Action** button. Wait 1–2 minutes and tap **CHECK** again in Play Integrity API Checker.
2. **Refresh the device fingerprint:**
   - Open **Magisk → Modules**, find **Play Integrity Fix [INJECT]**, and tap its **Action** button.
   - Connect your phone to your PC and run **`RunConfMod.bat`** again (this ensures `spoofProvider` stays turned off after the fingerprint refresh).
   - Wait 1–2 minutes and test again.
3. **Run the PC diagnostic:**
   - Double-click **`RunConfMod.bat`** on your Windows PC anytime things break—it will check your setup and automatically repair common configuration issues.