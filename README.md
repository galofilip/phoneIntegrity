# how to fix integrity check

> **⚠️ IMPORTANT:**
> This method is accurate as of this repository's latest update. If more than six months have passed since the last update, please verify with an AI assistant or online forums to ensure this method still works.
> additinaly this method uses magisk 31.1 if you want to use a later version you can or use this method and then update in the magisk app(this way might give you some trouble with updateing) or try to find anoter method online

## Requirements:
Before you begin, ensure your phone meets the following criteria:
* **a samsung phone**
*(note i did this way only with a52 and a32 but it should work with any samsung phone or android)*

* **rooted phone with magisk 31.1**
> (if its not use this tutorial that i made [samsungRooting](https://github.com/galofilip/samsungRooting) and root it, the tutorial tells to install magisk 30.7 i suggest installing it then updating but installing the latest version **should** work)
> if you have magisk but not 31.1 just update through the app

----------------------------------------------------------------------


# 1. download modules
* **Zygisk** - [zygisk-Assistant v2.1.4](https://github.com/snake-4/Zygisk-Assistant/releases) - "Zygisk-Assistant-v2.1.4-1013f8a-release.zip"

* **Play Integrity Fix** - [Play Integrity Fix [INJECT] inject-s v4.9](https://github.com/KOWX712/PlayIntegrityFix/releases) - "layIntegrityFix_v4.9-inject-s.zip"

* **TrickyStore** - (Tricky-Store 1.4.1)[https://github.com/5ec1cff/TrickyStore/releases] - "Tricky-Store-v1.4.1-245-72b2e84-release.zip"

* **TrickyBox** - (TrickBox V1)[https://github.com/GueRapii/TrickBox/releases] - "TrickyBox.zip"

* **KsuWebUI** - (KsuWebUIStandalone v1.0-59)[https://github.com/KOWX712/KsuWebUIStandalone/releases] - "KsuWebUI-v1.0-59-release.apk"

> **⚠️ WARNING:** 
> please do not open or flash any of these now, it will be done later

## 2. setting up before flashing
Open Magisk → Settings: enable Zygisk, leave Enforce DenyList OFF, and open Configure DenyList to check your banking/target apps (do not add Google Play Services or Play Store).

## 3. Flash the Core Modules
1. Go to Magisk → Modules → Install from storage and flash:
* Zygisk Assistant
* Play Integrity Fix [INJECT]
* and TrickyStore
2. then reboot

