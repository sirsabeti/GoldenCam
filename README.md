# GoldenCam — نسخه ۱

دوربین آیفون با اورلی‌های کادربندی (یک‌سوم، Phi، مارپیچ طلایی، مثلث طلایی، قطرها، مرکز)، تراز افق، زوم و ذخیره در گالری.
حداقل iOS 17.

## ۱. گذاشتن روی GitHub
1. در github.com یک ریپوی جدید بساز (مثلاً `GoldenCam`).
2. «uploading an existing file» را بزن و **محتوای** این پوشه (نه خود پوشه) را بکش و رها کن — پوشه‌ی `.github` هم باید آپلود شود.
3. Commit کن. بیلد خودکار شروع می‌شود.

## ۲. گرفتن فایل IPA
1. تب **Actions** → آخرین اجرای «Build IPA».
2. بعد از تیک سبز (حدود ۵ دقیقه)، از بخش **Artifacts** فایل `GoldenCam-ipa` را دانلود و از zip در بیاور.

## ۳. نصب روی آیفون با Sideloadly (ویندوز)
1. iTunes و iCloud را از **سایت اپل** نصب کن (نسخه‌ی Microsoft Store نه).
2. Sideloadly را از sideloadly.io نصب کن.
3. آیفون را با کابل وصل کن و روی گوشی «Trust» را بزن.
4. فایل IPA را داخل Sideloadly بکش، Apple ID را وارد کن، Start.
5. روی آیفون: Settings → General → VPN & Device Management → Apple ID خودت → Trust.
6. Settings → Privacy & Security → Developer Mode → روشن → ری‌استارت.

اعتبار نصب با Apple ID رایگان ۷ روزه است؛ بعدش فقط مرحله‌ی ۳ را تکرار کن.

## تغییر دادن کد
هر فایلی در `Sources/` عوض شود و Commit شود، بیلد جدید خودکار ساخته می‌شود.
