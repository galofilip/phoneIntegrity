# how to fix integrity check

> **⚠️ IMPORTANT:**
> This method is accurate as of this repository's latest update. If more than six months have passed since the last update, please verify with an AI assistant or online forums to ensure this method still works.
> additinaly this method uses magisk 31.1 if you want to use a later version you can or use this method and then update in the magisk app(this way might give you some trouble with updateing) or try to find anoter method online

## Requirements:
Before you begin, ensure your phone meets the following criteria:
* **a samsung phone**
*(note: i did this way only with a52 and a32 but it should work with any samsung phone or android)*

* **rooted phone with magisk 31.1**
*(note: if its not use this tutorial that i made [samsungRooting](https://github.com/galofilip/samsungRooting) and root it, the tutorial tells to install magisk 30.7 i suggest installing it then updating but installing the latest version **should** work)*\
\
*(if you have magisk but not 31.1 just update through the app)*

----------------------------------------------------------------------


## 1. download modules
go to these links and press the zip file mentioned in each link
* **Zygisk** - [zygisk-Assistant v2.1.4](https://github.com/snake-4/Zygisk-Assistant/releases) - file name: Zygisk-Assistant-v2.1.4-1013f8a-release.zip

* **Play Integrity Fix** - [Play Integrity Fix [INJECT] inject-s v4.9](https://github.com/KOWX712/PlayIntegrityFix/releases) - file name: layIntegrityFix_v4.9-inject-s.zip

* **TrickyStore** - [Tricky-Store 1.4.1](https://github.com/5ec1cff/TrickyStore/releases) - file name: Tricky-Store-v1.4.1-245-72b2e84-release.zip

* **TrickyBox** - [TrickBox V1](https://github.com/GueRapii/TrickBox/releases) - file name: TrickyBox.zip

*(optinal, install only if things dosnt work to help you debug)* * **KsuWebUI** - [KsuWebUIStandalone v1.0-59](https://github.com/KOWX712/KsuWebUIStandalone/releases) - file name: KsuWebUI-v1.0-59-release.apk

> **⚠️ WARNING:** 
> please do not open or flash any of these now, it will be done later

## 2. setting up before flashing
Open Magisk → Settings: enable Zygisk, leave Enforce DenyList OFF, and open Configure DenyList to check your banking/target apps (do not add Google Play Services or Play Store).

then reboot

## 3. Flash the Core Modules
1. Go to Magisk → Modules → Install from storage and flash:
* Zygisk Assistant
* Play Integrity Fix [INJECT]
* and TrickyStore
2. then reboot

## 4. configoration
> **⚠️ IMPORTANT:**
> this works only on windows, if you have something else try to use ai or something else to convert this to your pc's os

1. open your pc
2. connect your phone with a cable to your pc and make sure that in the notification you see one that says "USB for file transfer" if not press on it and choose that
3. install this on your pc [confMod](https://github.com/galofilip/phoneIntegrity/releases) - file name: modConf-v1.0.zip
// make sure this file name and url are right
4. go to your folder explorer extract the new folder in downloads and then run RunConfMod.bat, this file configers the modules and their file and if it finds commen errors fixs them and writes it

> **⚠️ WARNING:** 
> its not liklly but if it shows errors try to use the info it gives and the internet or ai to fix the error

## 5. finishing touches
1. Flash TrickyBox.zip in Magisk if it asks you to press the Volume buttons press Volume Up (Yes). this will enable 12-hour automatic keybox checks. now reboot

> **⚠️ IMPORTANT:**
> the TrickyBox wont show in the Magisk → modules after the restart, its fine

2. now go to the google play store enter a google account and install Play Integrity API Checker after it installed tap CHECK once to confirm all three verdicts are green, if so you have sucssesfully passed play integrity check with a rooted phone

## what to do if things doesnt work
if you don't get the 3 green ✅ do this:
1. do Magisk → modules tap the action button in Tricky store, wait 1-2 minets then try to check again

2. if that dosnt work tap the action button in Play Integrity Fix[INJECT], wait 1-2 minets then try to check again. that **should** work