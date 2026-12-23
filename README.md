OpenWrt Captive Portal (ভাউচার ওয়াইফাই)

বাংলা | English

বাংলা

OpenWrt রাউটারে ভাউচার ভিত্তিক ওয়াইফাই পোর্টাল। ভাউচার, প্যাকেজ অর্ডার (বিকাশ Send Money, হাতে অনুমোদন), ফ্রি ইন্টারনেট, অ্যাডমিন প্যানেল ও টেলিগ্রাম নিয়ন্ত্রণ আছে।

যা লাগবে

• OpenWrt 22.03 বা নতুন সংস্করণের রাউটার
• রাউটারের WAN পোর্টে ইন্টারনেট সংযোগ
• একটি কম্পিউটার (Windows হলে PowerShell)

ইনস্টল

১. কম্পিউটার রাউটারের LAN বা ওয়াইফাইতে যুক্ত করুন।

২. PowerShell খুলে রাউটারে ঢুকুন:

ssh root@192.168.1.1

৩. রাউটারের পাসওয়ার্ড সেট করা না থাকলে সেট করুন:

passwd

৪. ইনস্টল কমান্ড চালান:

wget -O /tmp/i.sh https://raw.githubusercontent.com/MD-SHUVO2025/Captive-Poratal/main/install.sh && sh /tmp/i.sh

৫. শেষে DONE লেখা এলে ইনস্টল সম্পন্ন।

ইনস্টলের পরে

• ওয়াইফাই: http://192.168.1.1 → Network → Wireless থেকে নাম দিন, Encryption "No Encryption" রাখুন এবং Enable করুন।
• অ্যাডমিন প্যানেল: http://192.168.1.1:2081/cgi-bin/admin (ইউজার root, পাসওয়ার্ড রাউটারেরটি)।
• অ্যাডমিন থেকে পোর্টালের নাম, বিকাশ/হোয়াটসঅ্যাপ নম্বর ও প্যাকেজ ঠিক করুন।
• নিজের ডিভাইস Whitelist করুন, নইলে সেটিও পোর্টালে আটকাবে।

রাউটারের IP আলাদা হলে 192.168.1.1 এর জায়গায় সেটি লিখুন।

টেলিগ্রাম (ঐচ্ছিক)

১. BotFather থেকে বট বানিয়ে টোকেন নিন।

২. বটে Start চেপে hi পাঠান।

৩. রাউটারের SSH এ লিখুন:

tg YOUR_BOT_TOKEN
• নতুন অর্ডার এলে Approve / Cancel বাটনসহ মেসেজ আসবে।
• /devices লিখলে যুক্ত ডিভাইস, বর্তমান গতি, Block ও স্পিড লিমিট বাটন দেখাবে।
• প্রতিটি রাউটারের জন্য আলাদা বট ব্যবহার করুন।
• টোকেন কখনো GitHub বা অন্য কারো কাছে দেবেন না।

English

A voucher based Wi-Fi portal for OpenWrt routers, with vouchers, package orders (bKash Send Money, manual approval), free internet time, an admin panel and Telegram control.

Requirements

• A router running OpenWrt 22.03 or newer
• Internet on the router’s WAN port
• A computer (PowerShell on Windows)

Installation

1. Connect the computer to the router by LAN cable or Wi-Fi.
2. Log in to the router:
ssh root@192.168.1.1
3. Set a root password if there is none:
passwd
4. Run the installer:
wget -O /tmp/i.sh https://raw.githubusercontent.com/MD-SHUVO2025/Captive-Poratal/main/install.sh && sh /tmp/i.sh
5. The installation is finished when DONE appears.

After installation

• Wi-Fi: open http://192.168.1.1 → Network → Wireless, set a name, choose “No Encryption” and enable it.
• Admin panel: http://192.168.1.1:2081/cgi-bin/admin (user root, your router password).
• Set the portal name, bKash/WhatsApp numbers and packages in the admin panel.
• Whitelist your own device, otherwise it is blocked by the portal too.

If your router has a different IP, use it instead of 192.168.1.1.

Telegram (optional)

1. Create a bot with BotFather and copy its token.
2. Press Start in your bot and send hi.
3. In the router’s SSH session run:
tg YOUR_BOT_TOKEN
• New orders arrive with Approve / Cancel buttons.
• Send /devices to see connected devices, current speed, and block and speed limit buttons.
• Use a separate bot for each router.
• Never share the token or upload it to GitHub.
