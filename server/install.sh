#!/bin/bash

if [ "$EUID" -ne 0 ]
  then echo "Spusťte tento script jako root."
  exit
fi

#instalace balicku
apt-get install nodejs -y || { echo "Systému se nepodařilo nainstalovat potřebné balíky. V instalaci číselníku nelze pokračovat. Tip: Zkontrolujte si připojení k internetu."; exit 1; }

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
cp ./etc/avahi/services/kancional.service /etc/avahi/services/

#uprava avahi konfigurace
sed -i 's/#host-name=foo/host-name=kancional/g' /etc/avahi/avahi-daemon.conf
systemctl restart avahi-daemon.service

#instalace serveru

cp ./lib/systemd/system/* /lib/systemd/system/
chmod 0644 /lib/systemd/system/startup.service
chown root:root /lib/systemd/system/startup.service

if [ -d ./usr/bin ] ; then
    cp ./usr/bin/* /usr/bin/ || true
    [ -e /usr/bin/startup ] && chmod 0755 /usr/bin/startup
fi

rm -f /var/www/html/index.html
mkdir -p /var/www/html
cp -r ./var/www/html/. /var/www/html/
find /var/www/html -type d -exec chmod 0755 {} +
find /var/www/html -type f -exec chmod 0644 {} +
chown -R root:root /var/www/html
mkdir -p /var/www/html/images
chown kancional:kancional /var/www/html/images
chown kancional:kancional /var/www/html/number

sudo systemctl enable startup
sudo systemctl start startup

echo "Číselník nainstalován. Heslo je uloženo v $PASSWORD_FILE. Restartujte zařízení příkazem - reboot."
