#!/bin/bash

if [ "$EUID" -ne 0 ]
  then echo "Spusťte tento script jako root."
  exit
fi

# Detekce verze OS
. /etc/os-release
IS_BOOKWORM_PLUS=false
case "$VERSION_CODENAME" in
    jessie|stretch|buster|bullseye)
        IS_BOOKWORM_PLUS=false
        ;;
    *)
        IS_BOOKWORM_PLUS=true
        ;;
esac

# Dotaz na typ zobrazovacího zařízení
USE_CEC=false
read -p "Jaké zobrazovací zařízení bude připojeno - televize nebo monitor? (t/m): " CEC_ANSWER
if [ "$CEC_ANSWER" = "t" ] ; then
    USE_CEC=true
fi

# Značka instalace s televizí
if [ "$USE_CEC" = true ] ; then
    touch /etc/kancional-tv
else
    rm -f /etc/kancional-tv
fi

#instalace balicku
PACKAGES="apache2 nodejs php"
if [ "$USE_CEC" = true ] ; then
    PACKAGES="$PACKAGES v4l-utils"
fi
if [ "$IS_BOOKWORM_PLUS" = true ] ; then
    PACKAGES="$PACKAGES wlopm wtype x11-xserver-utils x11-utils"
elif [ "$USE_CEC" = true ] ; then
    PACKAGES="$PACKAGES x11-xserver-utils"
fi
apt-get install $PACKAGES -y || { echo "Systému se nepodařilo nainstalovat potřebné balíky. V instalaci číselníku nelze pokračovat. Tip: Zkontrolujte si připojení k internetu."; exit 1; }

# systémový uživatel pro server (nepoužívá root)
if ! getent group kancional >/dev/null 2>&1 ; then
    groupadd --system kancional
fi
if ! id -u kancional >/dev/null 2>&1 ; then
    useradd --system --gid kancional --no-create-home --shell /usr/sbin/nologin kancional
fi

# heslo serveru mimo webroot
PASSWORD_FILE="/etc/kancional-server-password"
if [ ! -s "$PASSWORD_FILE" ] ; then
    if [ -n "${KANCIONAL_PASSWORD:-}" ] ; then
        SERVER_PASSWORD="$KANCIONAL_PASSWORD"
    else
        while true ; do
            read -r -s -p "Zadejte heslo serveru (minimálně 8 znaků): " SERVER_PASSWORD
            echo
            if [ "${#SERVER_PASSWORD}" -lt 8 ] || [ "$SERVER_PASSWORD" = "SET-YOUR-PASSWORD" ] ; then
                echo "Heslo je příliš krátké nebo nepovolené, zkuste to znovu."
                continue
            fi
            read -r -s -p "Zadejte heslo znovu: " SERVER_PASSWORD2
            echo
            if [ "$SERVER_PASSWORD" != "$SERVER_PASSWORD2" ] ; then
                echo "Hesla se neshodují, zkuste to znovu."
                continue
            fi
            break
        done
    fi
    if [ "${#SERVER_PASSWORD}" -lt 8 ] || [ "$SERVER_PASSWORD" = "SET-YOUR-PASSWORD" ] ; then
        echo "Heslo musí mít alespoň 8 znaků a nesmí být výchozí."
        exit 1
    fi
    umask 027
    printf '%s' "$SERVER_PASSWORD" > "$PASSWORD_FILE"
    chown root:kancional "$PASSWORD_FILE"
    chmod 0640 "$PASSWORD_FILE"
    unset SERVER_PASSWORD SERVER_PASSWORD2
fi

#kopirovani nastaveni
cp ./etc/apache2/ports.conf /etc/apache2/
rm /etc/apache2/sites-available/000-default.conf
cp ./etc/apache2/sites-available/000-default.conf /etc/apache2/sites-available/
cp ./etc/avahi/services/kancional.service /etc/avahi/services/
cp ./etc/chromium.d/01-disable-update-check /etc/chromium.d/
cat ./etc/crontab >> /etc/crontab

#uprava avahi konfigurace
sed -i 's/#host-name=foo/host-name=kancional/g' /etc/avahi/avahi-daemon.conf
systemctl restart avahi-daemon.service

#instalace ciselniku a serveru

cp ./lib/systemd/system/* /lib/systemd/system/
chmod 0644 /lib/systemd/system/{serverstart,startup}.service
chown root:root /lib/systemd/system/{serverstart,startup}.service

cp ./usr/bin/* /usr/bin/
chmod 0755 /usr/bin/{donoff,startup,set-resolution}
chown root:root /usr/bin/donoff
chown root:root /usr/bin/set-resolution
chown pi:pi /usr/bin/startup

rm -f /var/www/html/index.html
cp ./var/www/html/* /var/www/html/
find /var/www/html -type d -exec chmod 0755 {} +
find /var/www/html -type f -exec chmod 0644 {} +
chown -R root:root /var/www/html

mkdir -p /var/www/server
cp -r ./var/www/server/. /var/www/server/
find /var/www/server -type d -exec chmod 0755 {} +
find /var/www/server -type f -exec chmod 0644 {} +
chown -R root:root /var/www/server
mkdir -p /var/www/server/images
chown kancional:kancional /var/www/server/images
chown kancional:kancional /var/www/server/number

if [ "$IS_BOOKWORM_PLUS" = false ] ; then
    # nastavení běhu na x11
    sed /etc/lightdm/lightdm.conf -i -e "s/^#\\?user-session.*/user-session=LXDE-pi-x/"
    sed /etc/lightdm/lightdm.conf -i -e "s/^#\\?autologin-session.*/autologin-session=LXDE-pi-x/"
    sed /etc/lightdm/lightdm.conf -i -e "s/^#\\?greeter-session.*/greeter-session=pi-greeter/"
    echo "Přepnuto na prostředí x11"
fi

# Nastavení napájení
sed -i 's/#xserver-command=X/xserver-command=X -s 0 dpms/g' /etc/lightdm/lightdm.conf
if [ "$IS_BOOKWORM_PLUS" = false ] && [ "$USE_CEC" = false ] ; then
    if [ -e /boot/firmware/config.txt ] ; then
        sed -i 's/^dtoverlay/#dtoverlay/g' /boot/firmware/config.txt
    else
        sed -i 's/^dtoverlay/#dtoverlay/g' /boot/config.txt
    fi
fi

# Prevence hotplug waggle na Bookworm+
if [ "$IS_BOOKWORM_PLUS" = true ] ; then
    if [ -e /boot/firmware/cmdline.txt ] ; then
        CMDLINE_FILE="/boot/firmware/cmdline.txt"
    else
        CMDLINE_FILE="/boot/cmdline.txt"
    fi
    # Používá se jen jeden HDMI výstup; vynucený prázdný druhý port by držel fantomový výstup
    HDMI_PORTS=$(ls -d /sys/class/drm/card*-HDMI-A-* 2>/dev/null | sed -E 's/.*HDMI-A-([0-9]+)$/\1/' | sort -n -u)
    if [ "$(echo "$HDMI_PORTS" | grep -c '^[0-9][0-9]*$')" -le 1 ] ; then
        HOTPLUG_PORT=1
    else
        CONNECTED=$(for N in $HDMI_PORTS ; do
            grep -qx connected /sys/class/drm/card*-HDMI-A-$N/status 2>/dev/null && echo "$N"
        done)
        if [ "$CONNECTED" = "1" ] || [ "$CONNECTED" = "2" ] ; then
            HOTPLUG_PORT=$CONNECTED
        else
            echo "Nepodařilo se jednoznačně zjistit, do kterého HDMI portu Raspberry Pi je displej zapojen."
            read -p "Do kterého portu je zapojen? (1 = HDMI0 blíže konektoru napájení, 2 = HDMI1): " HOTPLUG_PORT
            echo "$HOTPLUG_PORT" | grep -qE '^[12]$' || HOTPLUG_PORT=1
        fi
    fi
    sed -i 's/ vc4\.force_hotplug=[0-9]*//g' "$CMDLINE_FILE"
    sed -i "s/\$/ vc4.force_hotplug=$HOTPLUG_PORT/" "$CMDLINE_FILE"
    echo "Vynucen HDMI výstup portu $HOTPLUG_PORT."
fi

# Uložení EDID televize, aby rozlišení i HDMI-CEC fungovaly i v pohotovostním režimu TV
if [ "$IS_BOOKWORM_PLUS" = true ] && [ "$USE_CEC" = true ] ; then
    /usr/bin/set-resolution
fi

sudo usermod -aG video www-data

# Na Bookworm+ povolit www-data spouštět wlopm jako pi (pro ovládání displeje z PHP)
if [ "$IS_BOOKWORM_PLUS" = true ] ; then
    echo "www-data ALL=(pi) NOPASSWD: /usr/bin/wlopm" > /etc/sudoers.d/donoff
    chmod 0440 /etc/sudoers.d/donoff
fi

# Na Bookworm+ nastavit skrytí kurzoru přes labwc
if [ "$IS_BOOKWORM_PLUS" = true ] ; then
    LABWC_DIR="/home/pi/.config/labwc"
    mkdir -p "$LABWC_DIR"

    # Zkopírovat systémový rc.xml pokud lokální neexistuje
    if [ ! -e "$LABWC_DIR/rc.xml" ] ; then
        cp /etc/xdg/labwc/rc.xml "$LABWC_DIR/rc.xml"
    fi

    # Přidat keybind pro HideCursor pokud ještě není
    if ! grep -q 'HideCursor' "$LABWC_DIR/rc.xml" ; then
        sed -i '/<\/keyboard>/i\    <keybind key="A-W-h">\n      <action name="HideCursor" \/>\n    <\/keybind>' "$LABWC_DIR/rc.xml"
    fi

    chown -R pi:pi "$LABWC_DIR"
fi

sudo systemctl enable serverstart
sudo systemctl start serverstart
sudo systemctl enable startup

echo "Číselník nainstalován. Heslo je uloženo v $PASSWORD_FILE. Restartujte zařízení příkazem - reboot."
