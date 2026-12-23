#!/bin/sh
# New router setup + captive portal install (OpenWrt 22.03 or newer)
command -v nft >/dev/null || { echo "OpenWrt 22.03+ (nftables) is required"; exit 1; }
grep -q '^root:\$' /etc/shadow || { echo "Set a root password first: passwd"; exit 1; }

IP=$(uci -q get network.lan.ipaddr | awk '{print $1}'); IP=${IP%/*}
[ -n "$IP" ] || { echo "LAN IP not found"; exit 1; }

mkdir -p /etc/hotspot /www-hs/cgi-bin /www-hsadm/cgi-bin /tmp/hs
[ -s /etc/hotspot/config ] || cat > /etc/hotspot/config <<CFG
LAN_IP=$IP
NAME="SH WIFI ZONE"
FREE_MIN=5
FREE_KBPS=64
CFG
for f in vouchers whitelist blocked names; do touch /etc/hotspot/$f; done

cat > /etc/init.d/hotspot <<'INIT'
#!/bin/sh /etc/rc.common
START=99
USE_PROCD=1
start_service() {
	procd_open_instance
	procd_set_param command /bin/sh /usr/bin/hs daemon
	procd_set_param respawn 3600 5 0
	procd_close_instance
}
stop_service() {
	nft delete table inet hs 2>/dev/null
}
INIT
chmod +x /etc/init.d/hotspot

echo '<meta http-equiv="refresh" content="0;url=/cgi-bin/portal">' > /www-hs/index.html
echo '<meta http-equiv="refresh" content="0;url=/cgi-bin/admin">' > /www-hsadm/index.html
echo '/:root:$p$root' > /etc/hotspot/httpd.conf

uci -q delete uhttpd.hs
uci set uhttpd.hs=uhttpd
uci add_list uhttpd.hs.listen_http="0.0.0.0:2080"
uci set uhttpd.hs.home=/www-hs
uci set uhttpd.hs.cgi_prefix=/cgi-bin
uci set uhttpd.hs.error_page=/cgi-bin/portal
uci -q delete uhttpd.hsadm
uci set uhttpd.hsadm=uhttpd
uci add_list uhttpd.hsadm.listen_http="$IP:2081"
uci set uhttpd.hsadm.home=/www-hsadm
uci set uhttpd.hsadm.cgi_prefix=/cgi-bin
uci set uhttpd.hsadm.config=/etc/hotspot/httpd.conf
uci commit uhttpd

# speed limits do not work with flow offloading
uci -q set firewall.@defaults[0].flow_offloading=0
uci -q set firewall.@defaults[0].flow_offloading_hw=0
uci commit firewall
uci set system.@system[0].zonename='Asia/Dhaka'
uci set system.@system[0].timezone='<+06>-6'
uci commit system
/etc/init.d/system reload
/etc/init.d/firewall restart
/etc/init.d/hotspot enable

# ---- portal files (from the GitHub repo) ----
touch /etc/hotspot/limits /etc/hotspot/orders /etc/hotspot/used
# default packages (only if the list is empty)
mkdir -p /etc/hotspot
[ -s /etc/hotspot/packages ] || cat > /etc/hotspot/packages <<'PKG'
1 Hour|5|5|Mbps|Fast short-stay access
1 Day|10|8|Mbps|Full-day high-speed Wi-Fi
7 Day|50|10|Mbps|One week connectivity
30 Day|120|15|Mbps|Monthly broadband
PKG
cat > /tmp/h <<'XEND'
#!/bin/sh
. /etc/hotspot/config
D=/etc/hotspot
T=/tmp/hs
mkdir -p $T
touch $T/free

up() { cut -d. -f1 /proc/uptime; }
ip_of() {
i=$(awk -v m="$1" 'tolower($2)==m{print $3; exit}' /tmp/dhcp.leases 2>/dev/null)
[ -n "$i" ] || i=$(awk -v m="$1" 'tolower($4)==m{print $1; exit}' /proc/net/arp)
echo "$i"
}
lc() { echo "$1" | tr 'A-F' 'a-f'; }
valid_mac() { echo "$1" | grep -qE '^([0-9a-f]{2}:){5}[0-9a-f]{2}$'; }

gen() {
. /etc/hotspot/config
touch $D/limits $D/blocked
now=$(date +%s); u=$(up)
{
while read -r m rest; do [ -n "$m" ] && echo "$m 0"; done < $D/whitelist
awk -F'|' -v n="$now" '$5!="" && $6>n {print $5, $3}' $D/vouchers
awk -v u="$u" -v k="$FREE_KBPS" '$2>u {print $1, k}' $T/free
} | awk -v f=$D/blocked 'BEGIN{while((getline l < f)>0){split(l,x," "); b[x[1]]=1}} !b[$1] && !seen[$1]++' > $T/active
A=""; N=""; L=""
while read -r m k; do
A="$A
iifname \"br-lan\" ether saddr $m accept"
N="$N
ether saddr $m return"
l=$(awk -v m="$m" '$1==m{print $2; exit}' $D/limits)
[ -n "$l" ] && k=$l
ip=$(ip_of "$m")
if [ "$k" -gt 0 ] && [ -n "$ip" ]; then
r=$k
[ "$r" -gt 0 ] || r=1
L="$L
ip saddr $ip limit rate over $r kbytes/second burst 64 kbytes drop
ip daddr $ip limit rate over $r kbytes/second burst 64 kbytes drop"
fi
done < $T/active
while read -r m rest; do
[ -n "$m" ] && A="
		iifname \"br-lan\" ether saddr $m drop$A"
done < $D/blocked
cat <<NFT
table inet hs
delete table inet hs
table inet hs {
chain speed {
type filter hook forward priority -5; policy accept;$L
}
chain gate {
type filter hook forward priority -4; policy accept;
iifname "br-lan" meta nfproto ipv6 reject$A
iifname "br-lan" reject
}
chain redir {
type nat hook prerouting priority -105; policy accept;
iifname != "br-lan" return$N
ip daddr != $LAN_IP tcp dport 80 redirect to :2080
}
}
NFT
}

apply() {
gen > $T/new.$$
if ! cmp -s $T/new.$$ $T/cur.nft || ! nft list table inet hs >/dev/null 2>&1; then
if nft -f $T/new.$$; then cp $T/new.$$ $T/cur.nft; fi
fi
rm -f $T/new.$$
}

minutes() {
n=${1%[dhm]}
case "$n" in ''|*[!0-9]*) return 1;; esac
case "$1" in
*d) echo $((n * 1440));;
*h) echo $((n * 60));;
*) echo $n;;
esac
}

add() { # code duration kbps price
m=$(minutes "$2") || { echo "Duration: 30m, 2h, 1d" >&2; return 1; }
for v in "$3" "$4"; do
case "$v" in ''|*[!0-9]*) echo "Speed (Kbps) and Price must be numbers" >&2; return 1;; esac
done
c=$(echo "$1" | tr 'a-z' 'A-Z' | tr -cd 'A-Z0-9-')
[ "$c" = AUTO ] && c=$(hexdump -n4 -e '4/1 "%02X"' /dev/urandom)
[ -n "$c" ] || return 1
grep -q "^$c|" $D/vouchers && { echo "$c already exists" >&2; return 1; }
echo "$c|$m|$3|$4||0" >> $D/vouchers
echo "$c"
}

case "$1" in
add) [ $# -eq 5 ] || { echo "hs add CODE|auto 1d 5000 15"; exit 1; }
add "$2" "$3" "$4" "$5";;
bulk) [ $# -eq 5 ] || { echo "hs bulk 10 1d 5000 15"; exit 1; }
i=0; while [ $i -lt "$2" ]; do add auto "$3" "$4" "$5" || break; i=$((i + 1)); done;;
list) now=$(date +%s)
awk -F'|' -v n="$now" '{s="new"; if($5!="") s=($6>n ? int(($6-n)/60) " min left" : "expired"); printf "%-12s %6s min %6s KB/s %4s Tk  %s %s\n",$1,$2,$3,$4,s,$5}' $D/vouchers;;
del) c=$(echo "$2" | tr 'a-z' 'A-Z' | tr -cd 'A-Z0-9-')
[ -n "$c" ] && sed -i "/^$c|/d" $D/vouchers; apply;;
allow) m=$(lc "$2"); valid_mac "$m" || { echo "Invalid MAC"; exit 1; }
grep -q "^$m" $D/whitelist || echo "$m $3" >> $D/whitelist; apply;;
deny) m=$(lc "$2"); valid_mac "$m" || { echo "Invalid MAC"; exit 1; }
sed -i "/^$m/d" $D/whitelist; apply;;
status) apply; echo "MAC               KB/s (0 = no limit)"; cat $T/active;;
apply) apply;;
daemon) rm -f $T/cur.nft; while true; do apply; sleep 5; done;;
*) echo "hs add | bulk | list | del | allow | deny | status";;
esac
XEND
cat > /tmp/p <<'XEND'
#!/bin/sh
. /etc/hotspot/config
D=/etc/hotspot
T=/tmp/hs
gn() { sed -n "s/^$1=//p" $D/numbers 2>/dev/null | tr -cd '0-9+'; }
BK=$(gn B); WN=$(gn W); SN=$(gn S)
if [ "$HTTP_HOST" != "$LAN_IP:2080" ]; then
printf 'Status: 302 Found\r\nLocation: http://%s:2080/cgi-bin/portal\r\n\r\n' "$LAN_IP"
exit
fi
mac=$(awk -v i="$REMOTE_ADDR" '$1==i{print tolower($4); exit}' /proc/net/arp)
L() { i=0; while ! mkdir /tmp/hsw.d 2>/dev/null; do i=$((i+1)); [ $i -ge 5 ] && break; sleep 1; done; }
[ -s $D/name ] && NAME=$(cat $D/name)
msg=""
go=""
fm=""
val() { echo "$body" | tr '&' '\n' | sed -n "s/^$1=//p" | head -n1; }
blk=""
[ -n "$mac" ] && grep -q "^$mac" $D/blocked 2>/dev/null && blk=1
[ -n "$blk" ] && msg="&#2438;&#2474;&#2472;&#2494;&#2480; &#2465;&#2495;&#2477;&#2494;&#2439;&#2488;&#2463;&#2495; &#2476;&#2509;&#2482;&#2453; &#2453;&#2480;&#2494; &#2489;&#2479;&#2492;&#2503;&#2459;&#2503;&#2404;"
if [ "$REQUEST_METHOD" = POST ] && [ -n "$mac" ] && [ -z "$blk" ]; then
len=${CONTENT_LENGTH:-0}
[ "$len" -gt 300 ] && len=300
body=$(dd bs=1 count="$len" 2>/dev/null)
now=$(date +%s); u=$(cut -d. -f1 /proc/uptime)
act=$(val do)
L
case "$act" in
free)
fm=1
e=$(awk -v m="$mac" '$1==m{print $2; exit}' $T/free)
if [ -z "$e" ]; then
e=$((u + FREE_MIN * 60))
echo "$mac $e" >> $T/free
fi
if [ "$e" -gt "$u" ]; then
msg="&#2475;&#2509;&#2480;&#2495; &#2439;&#2472;&#2509;&#2463;&#2494;&#2480;&#2472;&#2503;&#2463; &#2458;&#2494;&#2482;&#2497; &#2438;&#2459;&#2503; ($FREE_MIN &#2478;&#2495;&#2472;&#2495;&#2463;)&#2404;"
else
msg="&#2438;&#2460;&#2453;&#2503;&#2480; &#2475;&#2509;&#2480;&#2495; &#2488;&#2478;&#2479;&#2492; &#2476;&#2509;&#2479;&#2476;&#2489;&#2494;&#2480; &#2489;&#2479;&#2492;&#2503; &#2455;&#2503;&#2459;&#2503;&#2404;"
fi
;;
code)
c=$(val code | tr 'a-z' 'A-Z' | tr -cd 'A-Z0-9-')
line=""
[ -n "$c" ] && line=$(grep "^$c|" $D/vouchers)
IFS='|' read -r code min kbps price vmac exp <<V
$line
V
if [ -z "$line" ]; then
sleep 2; msg="&#2477;&#2497;&#2482; &#2453;&#2507;&#2465;&#2404;"
elif [ -z "$vmac" ]; then
sed -i "s/^$c|.*/$c|$min|$kbps|$price|$mac|$((now + min * 60))/" $D/vouchers
msg="&#2439;&#2472;&#2509;&#2463;&#2494;&#2480;&#2472;&#2503;&#2463; &#2458;&#2494;&#2482;&#2497; &#2489;&#2479;&#2492;&#2503;&#2459;&#2503;&#2404;"
elif [ "$exp" -le "$now" ]; then
msg="&#2447;&#2439; &#2453;&#2507;&#2465;&#2503;&#2480; &#2478;&#2503;&#2479;&#2492;&#2494;&#2470; &#2486;&#2503;&#2487;&#2404;"
elif [ "$vmac" = "$mac" ]; then
msg="&#2439;&#2472;&#2509;&#2463;&#2494;&#2480;&#2472;&#2503;&#2463; &#2458;&#2494;&#2482;&#2497; &#2438;&#2459;&#2503;&#2404;"
else
msg="&#2447;&#2439; &#2453;&#2507;&#2465; &#2437;&#2472;&#2509;&#2479; &#2465;&#2495;&#2477;&#2494;&#2439;&#2488;&#2503; &#2476;&#2509;&#2479;&#2476;&#2489;&#2499;&#2468; &#2489;&#2458;&#2509;&#2459;&#2503;&#2404;"
fi;;
order)
n=$(val pkg | tr -cd '0-9')
ph=$(val phone | tr -cd '0-9' | cut -c1-11)
tx=$(val trx | tr 'a-z' 'A-Z' | tr -cd 'A-Z0-9' | cut -c1-20)
p=""
[ -n "$n" ] && p=$(sed -n "${n}p" $D/packages)
if [ -z "$p" ] || [ ${#ph} -ne 11 ] || [ ${#tx} -lt 8 ]; then
msg="&#2474;&#2509;&#2479;&#2494;&#2453;&#2503;&#2460;, &#2535;&#2535; &#2488;&#2434;&#2454;&#2509;&#2479;&#2494;&#2480; &#2472;&#2478;&#2509;&#2476;&#2480; &#2451; &#2488;&#2464;&#2495;&#2453; Transaction ID &#2470;&#2495;&#2472;&#2404;"
elif grep -q "|$tx|" $D/orders $D/used 2>/dev/null; then
msg="&#2447;&#2439; Transaction ID &#2438;&#2455;&#2503; &#2476;&#2509;&#2479;&#2476;&#2489;&#2494;&#2480; &#2489;&#2479;&#2492;&#2503;&#2459;&#2503;&#2404;"
elif grep -q "^$mac|" $D/orders; then
msg="&#2438;&#2474;&#2472;&#2494;&#2480; &#2447;&#2453;&#2463;&#2495; &#2437;&#2480;&#2509;&#2465;&#2494;&#2480; &#2437;&#2474;&#2503;&#2453;&#2509;&#2487;&#2494;&#2479;&#2492; &#2438;&#2459;&#2503;&#2404;"
elif [ $(wc -l < $D/orders) -ge 30 ]; then
msg="&#2447;&#2454;&#2472; &#2437;&#2480;&#2509;&#2465;&#2494;&#2480; &#2472;&#2503;&#2451;&#2479;&#2492;&#2494; &#2479;&#2494;&#2458;&#2509;&#2459;&#2503; &#2472;&#2494;, &#2453;&#2482; &#2453;&#2480;&#2497;&#2472;&#2404;"
else
IFS='|' read -r pd pp ps pu px <<V
$p
V
echo "$mac|$pd|$pp|$ps ${pu:-Mbps}|$ph|$tx|$(date '+%d-%m-%Y %I:%M %p')" >> $D/orders
if ! grep -q "^$mac$" $T/bonus 2>/dev/null; then
echo "$mac" >> $T/bonus
sed -i "/^$mac /d" $T/free
echo "$mac $((u + FREE_MIN * 60))" >> $T/free
fi
msg="&#2437;&#2480;&#2509;&#2465;&#2494;&#2480; &#2474;&#2494;&#2464;&#2494;&#2472;&#2507; &#2489;&#2479;&#2492;&#2503;&#2459;&#2503;&#2404; &#2447;&#2454;&#2472; WhatsApp &#2447; &#2453;&#2482; &#2470;&#2495;&#2472;&#2404;"
fi;;
esac
rmdir /tmp/hsw.d 2>/dev/null
/usr/bin/hs apply >/dev/null 2>&1
fi
now=$(date +%s)
pend=""
grep -q "^$mac|" $D/orders 2>/dev/null && [ -n "$mac" ] && pend=1
on=$(awk -F'|' -v m="$mac" -v n="$now" '$5==m && $6>n{print int(($6-n)/60); exit}' $D/vouchers)
fmsg=""
if [ -n "$fm" ]; then fmsg="<p class=w>$msg</p>"; msg=""; fi
if [ -n "$mac" ] && [ -z "$blk" ] && grep -qi "^$mac" $D/whitelist 2>/dev/null; then
printf 'Content-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\n\r\n'
echo "<!doctype html><meta charset=utf-8><meta name=viewport content='width=device-width,initial-scale=1'><title>$NAME</title><body style='font-family:sans-serif;text-align:center;padding:30px'><h2>$NAME</h2><p style='color:green;font-size:20px;font-weight:bold'>&#2439;&#2472;&#2509;&#2463;&#2494;&#2480;&#2472;&#2503;&#2463; &#2458;&#2494;&#2482;&#2497; &#2438;&#2459;&#2503;</p><small>$mac</small>"
exit
fi
warn=""
case "$mac" in
?[26ae]:*) warn="<p class=w>&#2438;&#2474;&#2472;&#2495; &#2476;&#2480;&#2509;&#2468;&#2478;&#2494;&#2472;&#2503; Random MAC &#2447; &#2453;&#2494;&#2472;&#2503;&#2453;&#2509;&#2463; &#2438;&#2459;&#2503;&#2472;&#2404;
&#2453;&#2507;&#2472;&#2507; &#2461;&#2494;&#2478;&#2503;&#2482;&#2494;&#2479;&#2492; &#2472;&#2494; &#2474;&#2465;&#2492;&#2468;&#2503; &#2458;&#2494;&#2439;&#2482;&#2503;
Device MAC &#2488;&#2495;&#2482;&#2503;&#2453;&#2509;&#2463; &#2453;&#2480;&#2497;&#2472;&#2404;</p>";;
esac
printf 'Content-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\n\r\n'
cat <<HTML
<!doctype html><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>$NAME</title>
<style>body{font-family:sans-serif;background:#eef4f5;margin:0;padding:10px;text-align:center}
main{max-width:400px;margin:auto}section{background:#fff;border-radius:14px;padding:14px;margin:10px 0}
input,button,.b{box-sizing:border-box;width:100%;padding:13px;margin:5px 0;font-size:17px;border-radius:8px;border:1px solid #bcd}
button,.b{display:block;background:#0b1b2b;color:#fff;text-decoration:none}.g{background:#25d366}.f{background:#0d9488}
.w{color:#c00;border:2px solid #c00;border-radius:8px;padding:10px;font-weight:bold;background:#fff}
.n{font-size:30px;font-weight:bold;color:#d12053;margin:6px 0}
select{box-sizing:border-box;width:100%;padding:13px;margin:6px 0 12px;font-size:17px;border-radius:10px;border:2px solid #cbd5e1;background:#fff}
.buy{display:block;padding:15px;border-radius:12px;background:#d31460;color:#fff;font-size:19px;font-weight:bold}
.ov{display:none;position:fixed;top:0;left:0;right:0;bottom:0;overflow:auto;background:rgba(0,0,0,.55);padding:14px}
#m:checked~.ov{display:block}.md{background:#fff;border-radius:22px;padding:16px;max-width:400px;margin:auto;text-align:left}
.md h3{margin:4px 0 16px}.x{float:right;background:#f1f5f9;border-radius:10px;padding:8px 13px;font-weight:bold}
.pm{display:inline-block;border:2px solid #d31460;background:#fdf0f6;color:#d31460;font-weight:bold;border-radius:10px;padding:10px 22px;margin:6px 0 12px}
.md>form>b{display:block;margin-top:4px}
.bk{border:2px dashed #ec6fa8;background:#fdf0f6;border-radius:14px;padding:12px;margin-bottom:12px}
.bk .c{width:auto;display:inline-block;background:#fff;color:#c0105a;border:2px solid #ec6fa8;padding:8px 20px}
.ok{background:#d31460;padding:16px;font-weight:bold}
.nb{border:2px solid #25d366;border-radius:14px;padding:10px;margin:8px 0}
.nb b{display:block}.nb span{display:block;font-size:26px;font-weight:bold;margin:4px 0}
.nb button{width:auto;display:inline-block;padding:8px 24px;margin:2px}</style>
<main><h2>$NAME</h2>$warn<p><b>$msg</b></p>$go
HTML
[ -n "$on" ] && echo "<p class=b>&#2439;&#2472;&#2509;&#2463;&#2494;&#2480;&#2472;&#2503;&#2463; &#2458;&#2494;&#2482;&#2497; &#2438;&#2459;&#2503;: $on &#2478;&#2495;&#2472;&#2495;&#2463; &#2476;&#2494;&#2453;&#2495;</p>"
[ -n "$pend" ] && [ -z "$go" ] && echo "<meta http-equiv=refresh content='15;url=/cgi-bin/portal'><p class=w>&#2438;&#2474;&#2472;&#2494;&#2480; &#2437;&#2480;&#2509;&#2465;&#2494;&#2480; &#2437;&#2472;&#2497;&#2478;&#2507;&#2470;&#2472;&#2503;&#2480; &#2437;&#2474;&#2503;&#2453;&#2509;&#2487;&#2494;&#2479;&#2492; &#2438;&#2459;&#2503;&#2404;</p>"
cat <<HTML
<section><form method="post"><input type="hidden" name="do" value="code">
<input name="code" placeholder="&#2477;&#2494;&#2441;&#2458;&#2494;&#2480; &#2453;&#2507;&#2465;" required><button>&#2439;&#2472;&#2509;&#2463;&#2494;&#2480;&#2472;&#2503;&#2463; &#2458;&#2494;&#2482;&#2497; &#2453;&#2480;&#2497;&#2472;</button></form></section>
<section><b>&#2475;&#2509;&#2480;&#2495; &#2439;&#2472;&#2509;&#2463;&#2494;&#2480;&#2472;&#2503;&#2463; &#2472;&#2495;&#2479;&#2492;&#2503; &#2453;&#2482; &#2470;&#2495;&#2472;</b>
<form method="post"><input type="hidden" name="do" value="free">
<button class="f">&#2475;&#2509;&#2480;&#2495; WiFi $FREE_MIN &#2478;&#2495;&#2472;&#2495;&#2463;</button></form>
$fmsg</section>
HTML
if [ -z "$pend" ]; then
cat <<HTML
<input type="checkbox" id="m" style="display:none"><label for="m" class="buy">&#128722; &#2474;&#2509;&#2479;&#2494;&#2453;&#2503;&#2460; &#2453;&#2495;&#2472;&#2497;&#2472;</label>
<div class="ov"><div class="md"><label for="m" class="x">&#10005;</label><h3>&#2474;&#2509;&#2479;&#2494;&#2453;&#2503;&#2460; &#2437;&#2480;&#2509;&#2465;&#2494;&#2480; &#2453;&#2480;&#2497;&#2472;</h3>
<form method="post"><input type="hidden" name="do" value="order">
<b>&#2474;&#2509;&#2479;&#2494;&#2453;&#2503;&#2460; &#2472;&#2495;&#2480;&#2509;&#2476;&#2494;&#2458;&#2472; &#2453;&#2480;&#2497;&#2472;</b><select name="pkg" id="s" onchange="am()" required>
HTML
awk -F'|' '{split($1,a," "); t=a[2]; if(t=="Hour")t="&#2456;&#2467;&#2509;&#2463;&#2494;"; else if(t=="Day")t="&#2470;&#2495;&#2472;"; else if(t=="Month")t="&#2478;&#2494;&#2488;"
printf "<option value=%d data-p=%s data-d=\"%s\">%s %s &#8212; &#2547;%s (%s %s)</option>\n", NR, $2, $5, a[1],  t, $2, $3, ($4==""?"Mbps":$4)}' $D/packages
cat <<HTML
</select><p id="pd" style="margin:0 0 12px;color:#475569"></p><b>&#2474;&#2503;&#2478;&#2503;&#2472;&#2509;&#2463; &#2478;&#2503;&#2469;&#2465;</b><div class="pm">bKash</div>
<div class="bk"><b>bKash</b> &#2472;&#2478;&#2509;&#2476;&#2480;&#2503; <b>&#2547;<span id="am"></span></b> Send Money &#2453;&#2480;&#2497;&#2472;:
<div class="n">$BK</div><button type="button" class="c" onclick="cp(this,'$BK')">Copy</button></div>
<b>&#2438;&#2474;&#2472;&#2494;&#2480; &#2478;&#2507;&#2476;&#2494;&#2439;&#2482; &#2472;&#2478;&#2509;&#2476;&#2480;</b><input name="phone" type="tel" inputmode="numeric" maxlength="11" pattern="[0-9]{11}" oninput="this.value=this.value.replace(/[^0-9]/g,'')" placeholder="01XXXXXXXXX" required>
<b>Transaction ID (TrxID)</b><input name="trx" maxlength="20" placeholder="E.G. BKA94X21PQ" required>
<button class="ok">&#2437;&#2480;&#2509;&#2465;&#2494;&#2480; &#2453;&#2472;&#2475;&#2494;&#2480;&#2509;&#2478; &#2453;&#2480;&#2497;&#2472;</button></form></div></div>
HTML
fi
cat <<HTML
<section><p class="w">&#2463;&#2494;&#2453;&#2494; &#2474;&#2494;&#2464;&#2494;&#2472;&#2507;&#2480; &#2474;&#2480; &#2437;&#2476;&#2486;&#2509;&#2479;&#2439; WhatsApp &#2447; &#2453;&#2482; &#2470;&#2495;&#2472;</p>
HTML
box() { [ -n "$2" ] && echo "<div class=nb><b>$1</b><span>$2</span><button type=button onclick=\"cp(this,'$2')\">Copy</button></div>"; }
if [ -n "$WN" ]; then
echo "<div class=nb><b>&#128172; WhatsApp</b><span>$WN</span><button type=button onclick=\"cp(this,'$WN')\">Copy</button></div>"
fi
if [ -n "$SN" ]; then
echo "<style>.hp{text-align:right}.hp summary{display:inline-block;background:#0b1b2b;color:#fff;border-radius:8px;padding:10px 24px;font-weight:bold;cursor:pointer}.hp .nb{text-align:center}</style>"
echo "<details class=hp><summary>&#9742; Help</summary><div class=nb><span>$SN</span><button type=button onclick=\"cp(this,'$SN')\">Copy</button></div></details>"
fi
cat <<HTML
<small>$mac</small></section></main>
<script>function am(){var s=document.getElementById('s');if(s&&s.selectedIndex>=0)document.getElementById('am').textContent=s.options[s.selectedIndex].getAttribute('data-p'),document.getElementById('pd').textContent=s.options[s.selectedIndex].getAttribute('data-d')}am();
function cp(b,n){var t=document.createElement('input');t.value=n;document.body.appendChild(t);
t.select();t.setSelectionRange(0,99);document.execCommand('copy');t.remove();b.textContent='Copied!'}</script>
HTML
XEND
cat > /tmp/a <<'XEND'
#!/bin/sh
. /etc/hotspot/config
D=/etc/hotspot
T=/tmp/hs
HS=/usr/bin/hs
[ -s $D/name ] && NAME=$(cat $D/name)
msg=""
touch $D/names $D/blocked
touch $D/limits $D/packages $D/orders $D/numbers
val() {
echo "$body" | tr '&' '\n' | sed -n "s/^$1=//p" | head -n1 |
sed 's/+/ /g; s/%3[Aa]/:/g; s/%2[Dd]/-/g'
}
num() {
n=$(val "$1" | tr -cd '0-9' | sed 's/^0*//' | cut -c1-6)
echo "${n:-0}"
}
L() { i=0; while ! mkdir /tmp/hsw.d 2>/dev/null; do i=$((i+1)); [ $i -ge 5 ] && break; sleep 1; done; }
txt() {
r=$(echo "$body" | tr '&' '\n' | sed -n "s/^$1=//p" | head -n1 | sed 's/+/ /g; s/%\([0-9A-Fa-f][0-9A-Fa-f]\)/\\x\1/g')
printf '%b' "$r" | tr -d '<>&"\\$`|\047\r\n' | head -c 120
}
dname() { awk -v m="$1" '$1==m{sub(/^[^ ]+ */,""); print; exit}' $D/names; }
safe() { tr -cd 'A-Za-z0-9 _.:-'; }
kbs() {
[ "$1" -gt 0 ] || { echo 0; return; }
if [ "$2" = Kbps ]; then r=$(($1 / 8)); else r=$(($1 * 125)); fi
[ "$r" -gt 0 ] || r=1
echo $r
}
su() { [ "$(val su)" = Kbps ] && echo Kbps || echo Mbps; }
tu() { case "$(val unit)" in Day|Month) val unit;; *) echo Hour;; esac; }
mins() {
q=${1% *}
case "$1" in *Month) echo $((q * 43200));; *Day) echo $((q * 1440));; *) echo $((q * 60));; esac
}
split_speed() { b=$(($1 * 8)); if [ $((b % 1000)) -eq 0 ]; then sv=$((b / 1000)); uv=Mbps; else sv=$b; uv=Kbps; fi; }
if [ "$REQUEST_METHOD" = POST ]; then
case "$HTTP_REFERER" in
"http://$HTTP_HOST/"*)
len=${CONTENT_LENGTH:-0}
[ "$len" -gt 1000 ] && len=1000
body=$(dd bs=1 count="$len" 2>/dev/null)
act=$(val do)
mac=$(val mac | tr 'A-F' 'a-f' | tr -cd '0-9a-f:')
c=$(val code | tr 'a-z' 'A-Z' | tr -cd 'A-Z0-9-' | cut -c1-20)
L
case "$act" in
ok|no)
tx=$(val trx | tr -cd 'A-Z0-9')
line=""
[ -n "$tx" ] && line=$(grep "|$tx|" $D/orders | head -n1)
if [ -z "$line" ]; then msg="Order not found"
else
IFS='|' read -r omac dur price speed ph x <<V
$line
V
if [ "$act" = ok ]; then
now=$(date +%s); m=$(mins "$dur")
n=${speed% *}; un=Mbps; case "$speed" in *Kbps) un=Kbps;; esac
awk -F'|' -v OFS='|' -v a="$omac" '$5==a{$6=0}{print}' $D/vouchers > /tmp/v && cat /tmp/v > $D/vouchers
echo "O-$tx|$m|$(kbs "$n" $un)|$price|$omac|$((now + m * 60))" >> $D/vouchers
echo "|$tx|" >> $D/used
sed -i "/^$omac /d" $D/limits
msg="Approved, internet is on"
else msg="Order cancelled"; fi
sed -i "/|$tx|/d" $D/orders
fi;;
add|bulk)
t=$(( $(num d) * 1440 + $(num h) * 60 + $(num m) ))
k=$(kbs "$(num speed)" "$(su)"); p=$(num price)
if [ "$t" -eq 0 ]; then msg="Enter a duration"
elif [ "$act" = add ]; then msg=$($HS add "${c:-auto}" "${t}m" "$k" "$p" 2>&1) || true
else
n=$(num count); [ "$n" -gt 100 ] && n=100
msg="$($HS bulk "$n" "${t}m" "$k" "$p" | wc -l) vouchers created"
fi;;
vsave|vrestore)
line=""
[ -n "$c" ] && line=$(grep "^$c|" $D/vouchers | head -n1)
if [ -z "$line" ]; then msg="Voucher not found"
else
IFS='|' read -r vc min kb price vmac exp <<V
$line
V
if [ "$act" = vrestore ]; then
new="$c|$min|$kb|$price||0"; msg="$c restored"
else
t=$(( $(num d) * 1440 + $(num h) * 60 + $(num m) ))
[ "$t" -gt 0 ] || t=$min
[ -n "$vmac" ] && exp=$((exp - min * 60 + t * 60))
new="$c|$t|$(kbs "$(num speed)" "$(su)")|$(num price)|$vmac|$exp"; msg="$c saved"
fi
sed -i "s/^$c|.*/$new/" $D/vouchers
fi;;
del) $HS del "$c" >/dev/null; msg="Deleted";;
allow) $HS allow "$mac" "$(txt name)" >/dev/null && msg="Added to whitelist" || msg="Invalid MAC";;
deny) $HS deny "$mac" >/dev/null && msg="Removed from whitelist" || msg="Invalid MAC";;
limit)
if [ ${#mac} -eq 17 ]; then
k=$(kbs "$(num speed)" "$(su)")
sed -i "/^$mac /d" $D/limits
[ "$k" -gt 0 ] && echo "$mac $k" >> $D/limits
msg="Speed limit saved"
fi;;
title)
n=$(txt title)
if [ -n "$n" ]; then printf '%s\n' "$n" > $D/name; NAME=$n; msg="Portal name saved"; else msg="Enter a name"; fi;;
rename)
if [ ${#mac} -eq 17 ]; then
n=$(txt name)
sed -i "/^$mac /d" $D/names
[ -n "$n" ] && echo "$mac $n" >> $D/names
msg="Device name saved"
fi;;
block)
if [ ${#mac} -eq 17 ]; then
grep -q "^$mac" $D/blocked || echo "$mac $(txt name)" >> $D/blocked
sed -i "/^$mac/d" $D/whitelist; msg="Device blocked"
fi;;
unblock)
[ ${#mac} -eq 17 ] && sed -i "/^$mac/d" $D/blocked && msg="Device unblocked";;
nums)
b=$(val B | tr -cd '0-9')
if [ ${#b} -ne 11 ]; then msg="bKash number must be 11 digits"
else
for k in B W S; do echo "$k=$(val $k | tr -cd '0-9' | cut -c1-14)"; done > $D/numbers
msg="Numbers saved"
fi;;
pkgadd|pkgsave)
q=$(num qty); p=$(num price); s=$(num speed); n=$(num id)
if [ "$q" -eq 0 ] || [ "$s" -eq 0 ]; then msg="Enter duration and speed"
else
line="$q $(tu)|$p|$s|$(su)|$(txt desc | tr -d '/')"
if [ "$act" = pkgadd ]; then echo "$line" >> $D/packages; msg="Package added"
elif [ "$n" -gt 0 ]; then sed -i "${n}s/.*/$line/" $D/packages; msg="Package saved"
fi
fi;;
pkgdel) n=$(num id); [ "$n" -gt 0 ] && sed -i "${n}d" $D/packages && msg="Package deleted";;
free)
m=$(num min); k=$(kbs "$(num speed)" "$(su)")
if [ "$m" -eq 0 ] || [ "$k" -eq 0 ]; then msg="Enter minutes and speed"
else
sed -i "s|^FREE_MIN=.*|FREE_MIN=$m|; s|^FREE_KBPS=.*|FREE_KBPS=$k|" /etc/hotspot/config
msg="Free internet setting saved"
fi;;
esac
rmdir /tmp/hsw.d 2>/dev/null
$HS apply >/dev/null 2>&1
. /etc/hotspot/config
[ -s $D/name ] && NAME=$(cat $D/name);;
*) msg="Request rejected";;
esac
fi
now=$(date +%s)
new=$(awk -F'|' '$5==""' $D/vouchers | wc -l)
sold=$(awk -F'|' '$5!=""{s+=$4} END{print s+0}' $D/vouchers)
on=$(cat $T/active 2>/dev/null | wc -l)
oc=$(cat $D/orders | wc -l)
con=$(awk '$6=="br-lan" && $3=="0x2"' /proc/net/arp | wc -l)
dot=""
[ "$oc" -gt 0 ] && dot="<i class=dot></i>"
opt() { for o in $2; do s=""; [ "$o" = "$1" ] && s=" selected"; echo "<option$s>$o</option>"; done; }
su_box() { echo "<select name=su>$(opt "$1" "Mbps Kbps")</select>"; }
lim() {
k=$(awk -v m="$1" '$1==m{print $2; exit}' $D/limits)
sv=0
[ -n "$k" ] && sv=$(((k * 8 + 999) / 1000))
case $sv in 0|1|2|5|10|20) cu=""; hd=" style=display:none";; *) cu=" selected"; hd="";; esac
o=""
for v in 0 1 2 5 10 20; do
s=""; [ $v = $sv ] && s=" selected"
t="$v Mbps"; [ $v = 0 ] && t="No limit"
o="$o<option value=$v$s>$t</option>"
done
echo "<form method=post class=r><input type=hidden name=do value=limit><input type=hidden name=mac value='$1'><select onchange='sl(this)'>$o<option value=c$cu>Custom</option></select><input name=speed type=number min=0 placeholder=Mbps value='$sv'$hd><button class=\"y sb\">Set</button></form>"
}
printf 'Content-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\n\r\n'
cat <<HTML
<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>($oc) Admin</title>
<style>*{box-sizing:border-box}body{font-family:sans-serif;font-size:13px;background:#eef3f4;color:#0f172a;margin:0 auto;padding:6px 6px 70px;max-width:480px}
header{background:#fff;border-radius:12px;padding:8px 10px;font-weight:bold;font-size:16px}
section{background:#fff;border-radius:14px;padding:10px;margin:7px 0}h4{margin:0 0 6px;font-size:14px}
input,select,button{padding:7px 5px;border:1px solid #cbd5e1;border-radius:8px;font-size:13px;width:100%;min-width:0;margin:2px 0;background:#f8fafc}
button{background:#0b1b2b;color:#fff;font-weight:bold}.y{background:#0d9488}.red{background:#b91c1c}
.r{display:flex;gap:4px}.r button{width:auto;flex:1}.r .sb{flex:0 0 72px}.r>form{flex:1;display:flex}.r>form button{flex:1}
.r>label{flex:1;min-width:0;font-weight:bold}
input,select,button{height:36px}.g{display:grid;grid-template-columns:1fr 1fr;gap:6px}.g section{margin:0}
.big{font-size:22px;font-weight:bold}.it{border:1px solid #e2e8f0;border-radius:10px;padding:8px;margin:6px 0}
summary{cursor:pointer;color:#0d9488;font-weight:bold;padding:4px 0}.tag{float:right;font-weight:bold;color:#0d9488}
.dot{display:inline-block;width:10px;height:10px;border-radius:50%;background:#e00}
.tab{display:none}.tab.on{display:block}
nav{position:fixed;left:6px;right:6px;bottom:6px;max-width:468px;margin:auto;display:flex;background:#0b1b22;border-radius:18px;padding:5px}
nav a{flex:1;text-align:center;color:#94a3b8;text-decoration:none;font-size:11px;font-weight:bold;padding:9px 0;border-radius:13px}
nav a.on{background:#2dd4bf;color:#04201c}
#c{display:none;flex-wrap:wrap;gap:8px}#c div{border:1px dashed #000;padding:8px;width:140px;text-align:center}
@media print{header,p,nav,.tab,.tab.on{display:none}#c{display:flex}}</style>
<header>$NAME</header><p style="margin:5px"><b>$msg</b></p>
<div class=tab id=home>
<div class=g><section>Online<div class=big>$on</div></section><section>Connected<div class=big>$con</div></section>
<section>New vouchers<div class=big>$new</div></section><section>Sales<div class=big>$sold Tk</div></section></div>
HTML
split_speed $FREE_KBPS
echo "<section><h4>Free Internet</h4><form method=post><input type=hidden name=do value=free><small>Minute</small><input name=min type=number min=1 value=$FREE_MIN>"
echo "<small>Speed</small><div class=r><input name=speed type=number min=1 value=$sv>$(su_box $uv)</div><small>$FREE_MIN min, max $((FREE_KBPS * FREE_MIN * 60 / 1000)) MB</small><button>Save</button></form></section>"
echo "<section><h4>Portal Name</h4><form method=post class=r><input type=hidden name=do value=title><input name=title maxlength=40 value='$NAME' required><button class='y sb'>Save</button></form></section>"
echo "<section><h4>Number</h4><form method=post><input type=hidden name=do value=nums>"
for k in B:bKash W:WhatsApp S:Help; do
v=$(sed -n "s/^${k%:*}=//p" $D/numbers | tr -cd '0-9')
echo "<small>${k#*:}</small><input name=${k%:*} type=tel maxlength=14 value='$v'>"
done
echo "<button>Save</button></form></section></div>"

echo "<div class=tab id=dev><section><h4>Connected device ($con)</h4>"
awk '$6=="br-lan" && $3=="0x2"{print $1, tolower($4)}' /proc/net/arp > /tmp/hs/con
ren() { echo "<details><summary>&#9998; Edit name</summary><form method=post class=r><input type=hidden name=do value=rename><input type=hidden name=mac value='$1'><input name=name maxlength=30 placeholder='Device name' value='$2'><button class='y sb'>Save</button></form></details>"; }
act() { echo "<form method=post $4><input type=hidden name=do value=$1><input type=hidden name=mac value='$2'><input type=hidden name=name value='$3'><button class='$5'>$6</button></form>"; }
bq="onsubmit=\"return confirm('Block this device?')\""
{
for i in $(iwinfo 2>/dev/null | awk '/ESSID/{print $1}'); do iwinfo $i assoclist 2>/dev/null; done | awk '/^..:..:/{print $1}'
while read -r ip mac; do { ping -c1 -W1 $ip >/dev/null 2>&1 && echo $mac; } & done < /tmp/hs/con
wait
} > /tmp/hs/up
while read -r ip mac; do
name=$(dname "$mac")
[ -n "$name" ] || name=$(awk -v m="$mac" 'tolower($2)==m{print $4; exit}' /tmp/dhcp.leases | safe)
[ "$name" = "*" ] && name=""
st="<font color=red>&#9679; Offline</font>"; grep -qix "$mac" /tmp/hs/up && st="<font color=green>&#9679; Online</font>"
grep -q "^$mac" $D/blocked && st="Blocked"
echo "<div class=it><span class=tag>$st</span><b>${name:-Unknown}</b><br><small>$ip - $mac</small>"
ren "$mac" "$name"
lim "$mac"
echo "<div class=r>"
if grep -q "^$mac" $D/whitelist; then act deny "$mac" "$name" "" "" "Remove whitelist"
else act allow "$mac" "$name" "" "" "Whitelist"; fi
if grep -q "^$mac" $D/blocked; then act unblock "$mac" "$name" "" y "Unblock"
else act block "$mac" "$name" "$bq" red "Block"; fi
echo "</div></div>"
done < /tmp/hs/con
echo "</section><section><h4>Blocked devices</h4>"
while read -r mac name; do
[ -n "$mac" ] || continue
n=$(dname "$mac"); echo "<div class=it><b>${n:-${name:-Unknown}}</b><br><small>$mac</small>"
act unblock "$mac" "" "" y "Unblock"
echo "</div>"
done < $D/blocked
echo "</section><section><h4>Whitelist</h4>"
while read -r mac name; do
n=$(dname "$mac"); echo "<div class=it><b>${n:-$name}</b><br><small>$mac</small>"
lim "$mac"
echo "<form method=post><input type=hidden name=do value=deny><input type=hidden name=mac value='$mac'><button class=red>Remove</button></form></div>"
done < $D/whitelist
echo "<form method=post><input type=hidden name=do value=allow><input name=mac placeholder='aa:bb:cc:dd:ee:ff' required><input name=name placeholder='Device name'><button>Add</button></form></section></div>"

timebox() { echo "<div class=r><input name=d type=number min=0 placeholder=Day value='$1'><input name=h type=number min=0 placeholder=Hr value='$2'><input name=m type=number min=0 placeholder=Min value='$3'></div>"; }
fields="$(timebox)
<div class=r><input name=speed type=number min=0 placeholder='Speed (Mbps)' required></div><input name=price type=number min=0 placeholder='Price Tk' required>"
echo "<div class=tab id=vou><div class=g>"
echo "<section><h4>Single</h4><form method=post><input type=hidden name=do value=add><input name=code placeholder='Code (optional)'>$fields<button>Create</button></form></section>"
echo "<section><h4>Bulk</h4><form method=post><input type=hidden name=do value=bulk><input name=count type=number min=1 max=100 value=10>$fields<button>Generate</button></form></section></div>"
echo "<section><h4>Vouchers</h4><button onclick='print()'>Print new cards</button>"
awk -F'|' -v n="$now" '{
s="New"; if($5!="") s=($6>n ? int(($6-n)/60)" min left" : "Expired")
b=$3*8; if(b%1000==0){sv=b/1000; u="Mbps"} else {sv=b; u="Kbps"}
d=int($2/1440); h=int($2%1440/60); m=$2%60
printf "<div class=it><span class=tag>%s</span><b>%s</b><br>%dd %dh %dm | %s | %s Tk<br><small>%s</small>\n", s, $1, d, h, m, ($3==0 ? "No limit" : sv " " u), $4, $5
if(s=="Expired") printf "<form method=post><input type=hidden name=do value=vrestore><input type=hidden name=code value=\"%s\"><button class=y>Restore</button></form>\n", $1
printf "<details><summary>Edit</summary><form method=post><input type=hidden name=code value=\"%s\">\n", $1
printf "<div class=r><label>Day<input name=d type=number min=0 value=%d></label><label>Hour<input name=h type=number min=0 value=%d></label><label>Minute<input name=m type=number min=0 value=%d></label></div>\n", d, h, m
printf "<div class=r><label>Speed (Mbps)<input name=speed type=number min=0 value=%d></label><label>Price (Tk)<input name=price type=number min=0 value=\"%s\"></label></div>\n", int(($3*8+999)/1000), $4
print "<div class=r><button class=y name=do value=vsave>Save</button><button class=red name=do value=del>Delete</button></div></form></details></div>"
}' $D/vouchers
echo "</section></div>"

echo "<div class=tab id=ord><section><h4>Order received ($oc)</h4>"
while IFS='|' read -r mac dur price speed ph tx at; do
[ -n "$tx" ] || continue
case "$speed" in *bps) ;; *) speed="$speed Mbps";; esac
echo "<div class=it>$at<br><b>$ph</b><br><b>$dur</b>, $speed, <b>$price Tk</b><br>TrxID: <b>$tx</b><br><small>$mac</small>"
echo "<form method=post class=r><input type=hidden name=trx value=$tx><button class=y name=do value=ok>Approve</button><button class=red name=do value=no>Cancel</button></form></div>"
done < $D/orders
echo "</section></div>"

echo "<div class=tab id=pkg><section><h4>Package list</h4>"
i=0
while IFS='|' read -r dur price spd un ds; do
[ -n "$dur" ] || continue
i=$((i+1)); un=${un:-Mbps}; es=$spd; [ $un = Kbps ] && es=$(((spd + 999) / 1000))
echo "<div class=it><span class=tag>$price Tk</span><b>$dur</b><br>$spd $un<br><small>$ds</small>"
echo "<details><summary>Edit</summary><form method=post><input type=hidden name=id value=$i><small>Duration</small><div class=r><input name=qty type=number min=1 value='${dur% *}'><select name=unit>$(opt "${dur#* }" "Hour Day Month")</select></div>"
echo "<small>Price (Tk)</small><input name=price type=number min=0 value='$price'><small>Speed (Mbps)</small><div class=r><input name=speed type=number min=1 value='$es'></div><small>Description</small><input name=desc maxlength=40 value='$ds'>"
echo "<div class=r><button class=y name=do value=pkgsave>Save</button><button class=red name=do value=pkgdel>Delete</button></div></form></details></div>"
done < $D/packages
echo "</section><section><h4>New package</h4><form method=post><input type=hidden name=do value=pkgadd><div class=r><input name=qty type=number min=1 placeholder=Duration required><select name=unit>$(opt Hour "Hour Day Month")</select></div>"
echo "<input name=price type=number min=0 placeholder=Price required><div class=r><input name=speed type=number min=1 placeholder='Speed (Mbps)' required></div><input name=desc maxlength=40 placeholder='Description'><button>Add Package</button></form></section></div>"

echo "<div id=c>"
awk -F'|' -v z="$NAME" '$5=="" {printf "<div>%s<br><b>%s</b><br>%s min - %s Tk</div>\n",z,$1,$2,$4}' $D/vouchers
echo "</div><nav><a href=#home>Home</a><a href=#dev>Devices</a><a href=#vou>Vouchers</a><a href=#ord>Orders $dot</a><a href=#pkg>Package</a></nav>"
cat <<'JS'
<script>var d=0,q=function(s){return document.querySelectorAll(s)};
function show(){var h=location.hash||'#home';q('.tab').forEach(function(t){t.classList.toggle('on','#'+t.id==h)});q('nav a').forEach(function(a){a.classList.toggle('on',a.getAttribute('href')==h)})}
onhashchange=function(){d=0;show();scrollTo(0,0)};show();
try{scrollTo(0,+sessionStorage.y||0);sessionStorage.y=0}catch(e){}
document.addEventListener('input',function(){d=1});
function sl(s){var i=s.nextElementSibling,c=s.value=='c';i.style.display=c?'':'none';i.required=c;i.value=c?'':s.value;if(c)i.focus()}
document.addEventListener('wheel',function(){var a=document.activeElement;if(a.type=='number')a.blur()},{passive:true});
document.addEventListener('submit',function(e){e.target.action='/cgi-bin/admin'+location.hash});
setInterval(function(){var a=document.activeElement.tagName;if(d||a=='INPUT'||a=='SELECT'||document.querySelector('details[open]'))return;
try{sessionStorage.y=scrollY}catch(e){}location.replace('/cgi-bin/admin?t='+Date.now()+location.hash)},10000)</script>
JS
XEND
if sh -n /tmp/h && sh -n /tmp/p && sh -n /tmp/a; then
cp /tmp/h /usr/bin/hs; cp /tmp/p /www-hs/cgi-bin/portal; cp /tmp/a /www-hsadm/cgi-bin/admin
chmod +x /usr/bin/hs /www-hs/cgi-bin/portal /www-hsadm/cgi-bin/admin
rm -rf /tmp/hsw.d /tmp/a /tmp/p /tmp/h; /etc/init.d/hotspot restart; echo ALL-OK
else echo "Script is incomplete, copy it again"; fi
/etc/init.d/uhttpd restart
echo "Admin: http://$IP:2081/cgi-bin/admin"


# ---- Telegram order notification with Approve/Cancel buttons ----
cat > /usr/bin/tg <<'TG'
#!/bin/sh
F=/etc/hotspot/telegram
[ -s $F ] && . $F
api() { # method data [timeout]
	uclient-fetch -q -T ${3:-10} -O - --post-data="$2" "https://api.telegram.org/bot$TG_TOKEN/$1" 2>/dev/null
}
enc() { echo "$1" | sed 's/%/%25/g; s/&/%26/g; s/+/%2B/g; s/ /+/g'; }
say() { api sendMessage "chat_id=$TG_CHAT&text=$(enc "$1")" >/dev/null; }
j() { jsonfilter -s "$r" -e "$1" 2>/dev/null; }

D=/etc/hotspot
adm() { echo "$1" | REQUEST_METHOD=POST HTTP_HOST=tg HTTP_REFERER=http://tg/ CONTENT_LENGTH=${#1} /www-hsadm/cgi-bin/admin >/dev/null 2>&1; }
devices() {
	T=/tmp/tgdev; : > $T
	awk '$6=="br-lan" && $3=="0x2"{print $1, tolower($4)}' /proc/net/arp > $T.arp
	while read -r ip mac; do { ping -c1 -W1 $ip >/dev/null 2>&1 && echo "$ip $mac" >> $T; } & done < $T.arp
	wait
	n=$(wc -l < $T)
	[ $n -gt 0 ] || { say "No device connected"; return; }
	{
		echo "table ip tgmon { chain f { type filter hook forward priority 10; policy accept;"
		while read -r ip mac; do echo "ip saddr $ip counter"; echo "ip daddr $ip counter"; done < $T
		echo "} }"
	} > $T.nft
	nft delete table ip tgmon 2>/dev/null
	nft -f $T.nft; sleep 5
	nft list table ip tgmon > $T.cnt
	nft delete table ip tgmon
	say "Connected devices: $n"
	while read -r ip mac; do
		name=$(awk -v m="$mac" '$1==m{sub(/^[^ ]+ */,""); print; exit}' $D/names)
		[ -n "$name" ] || name=$(awk -v m="$mac" 'tolower($2)==m{print $4; exit}' /tmp/dhcp.leases)
		# bytes in 5 seconds to Mbps
		spd=$(awk -v i="$ip" '$1=="ip" && $3==i { for(k=1;k<=NF;k++) if($k=="bytes") v[$2]=$(k+1)*8/5000000 } END{printf "Down %.2f Mbps, Up %.2f Mbps", v["daddr"], v["saddr"]}' $T.cnt)
		lim=$(awk -v m="$mac" '$1==m{printf "%.1f Mbps", $2*8/1000; exit}' $D/limits)
		st=""; b="b"; bt="Block"
		grep -q "^$mac" $D/blocked && { st=" [BLOCKED]"; b="u"; bt="Unblock"; }
		api sendMessage "chat_id=$TG_CHAT&text=$(enc "$name$st")%0A$ip%0A$mac%0A$(enc "$spd")%0ALimit:+$(enc "${lim:-package default}")&reply_markup={\"inline_keyboard\":[[{\"text\":\"$bt\",\"callback_data\":\"$b:$mac\"}],[{\"text\":\"1M\",\"callback_data\":\"l1:$mac\"},{\"text\":\"2M\",\"callback_data\":\"l2:$mac\"},{\"text\":\"5M\",\"callback_data\":\"l5:$mac\"},{\"text\":\"Default\",\"callback_data\":\"l0:$mac\"}]]}" >/dev/null
	done < $T
}

case "$1" in
order) # trx text
	[ -s $F ] || exit 0
	api sendMessage "chat_id=$TG_CHAT&text=$(enc "$3")&reply_markup={\"inline_keyboard\":[[{\"text\":\"✅Approve\",\"callback_data\":\"ok:$2\"},{\"text\":\"❌Cancel\",\"callback_data\":\"no:$2\"}]]}" >/dev/null;;
daemon)
	off=0
	while true; do
		[ -s $F ] || { sleep 30; continue; }
		. $F
		r=$(api getUpdates "offset=$off&limit=1&timeout=30&allowed_updates=[\"message\",\"callback_query\"]" 40) || { sleep 10; continue; }
		u=$(j '@.result[0].update_id')
		[ -n "$u" ] || { sleep 2; continue; }
		off=$((u + 1))
		if [ "$(j '@.result[0].message.from.id')" = "$TG_CHAT" ]; then
			case "$(j '@.result[0].message.text')" in /devices*) devices;; esac
		fi
		data=$(j '@.result[0].callback_query.data')
		[ -n "$data" ] || continue
		# only the owner can press the buttons
		[ "$(j '@.result[0].callback_query.from.id')" = "$TG_CHAT" ] || continue
		cb=$(j '@.result[0].callback_query.id')
		mid=$(j '@.result[0].callback_query.message.message_id')
		act=${data%%:*}
		mac=$(echo "${data#*:}" | tr -cd '0-9a-f:')
		case "$act" in
		b) adm "do=block&mac=$mac"; say "Blocked: $mac - send /devices to unblock"; continue;;
		u) adm "do=unblock&mac=$mac"; say "Unblocked: $mac"; continue;;
		l1|l2|l5|l0)
			v=${act#l}; adm "do=limit&mac=$mac&speed=$v&su=Mbps"
			[ $v = 0 ] && say "Limit removed: $mac" || say "Limit $v Mbps: $mac"
			continue;;
		esac
		tx=$(echo "${data#*:}" | tr -cd 'A-Z0-9')
		api answerCallbackQuery "callback_query_id=$cb" >/dev/null
		if [ -z "$tx" ] || ! grep -q "|$tx|" /etc/hotspot/orders; then
			say "TrxID $tx: already done or not found"
		elif [ "$act" = ok ] || [ "$act" = no ]; then
			# same code as the admin panel buttons
			adm "do=$act&trx=$tx"
			if grep -q "|$tx|" /etc/hotspot/orders; then say "TrxID $tx: failed, use admin panel"
			elif [ "$act" = ok ]; then say "✅ Approved: $tx - internet is on"
			else say "❌ Cancelled: $tx"; fi
		fi
		api editMessageReplyMarkup "chat_id=$TG_CHAT&message_id=$mid" >/dev/null
	done;;
*)
	[ -n "$1" ] || { echo "Use: tg BOT_TOKEN"; exit 1; }
	/etc/init.d/tgbot stop 2>/dev/null
	TG_TOKEN=$1
	id=$(api getUpdates "offset=0" | grep -o '"chat":{"id":-*[0-9]*' | tail -n1 | grep -o '[-0-9]*$')
	[ -n "$id" ] || { echo "Chat not found. Send 'hi' to your bot, then run again."; exit 1; }
	printf "TG_TOKEN='%s'\nTG_CHAT='%s'\n" "$1" "$id" > $F
	chmod 600 $F
	TG_CHAT=$id
	say "Router connected. New orders will arrive here."
	/etc/init.d/tgbot restart
	echo "OK - check Telegram";;
esac
TG
chmod +x /usr/bin/tg

cat > /etc/init.d/tgbot <<'INIT'
#!/bin/sh /etc/rc.common
START=99
USE_PROCD=1
start_service() {
	procd_open_instance
	procd_set_param command /bin/sh /usr/bin/tg daemon
	procd_set_param respawn 3600 5 0
	procd_close_instance
}
INIT
chmod +x /etc/init.d/tgbot
sed -i '/\/usr\/bin\/tg /d' /www-hs/cgi-bin/portal
sed -i '/>> \$D\/orders$/a\
/usr/bin/tg order "$tx" "New order: $pd, $pp Tk, Phone $ph, TrxID $tx" </dev/null >/dev/null 2>&1 \&' /www-hs/cgi-bin/portal
/etc/init.d/tgbot enable
/etc/init.d/tgbot restart
echo "TELEGRAM BUTTONS READY"

# ---- final check ----
[ -e /lib/libustream-ssl.so ] || echo "WARNING: HTTPS support missing, Telegram will not work. Install libustream-mbedtls and ca-bundle."
echo "DONE. Admin: http://$IP:2081/cgi-bin/admin (user: root)"
echo "Telegram (optional): tg BOT_TOKEN"
