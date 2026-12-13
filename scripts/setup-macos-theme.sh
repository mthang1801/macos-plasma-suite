#!/usr/bin/env bash
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIRECTORY=public

sudo dnf update -y 
sudo dnf install -y qt5-qttools kate curl wget rsync dconf sassc unzip zip
sudo dnf install nautilus gnome-terminal-nautilus gnome-weather gnome-maps gnome-calendar gnome-maps gnome-clocks vlc

unzip -o $DIRECTORY/plasma6macos-plasma-theme.zip -d $HOME/.local/share
mkdir -p $HOME/.themes

unzip -o $DIRECTORY/plasma6macos-gtk-theme.zip -d $HOME/.themes
mkdir -p "$HOME/.config/gtk-4.0"
ln -sf "$HOME/.themes/MacTahoe-Light/gtk-4.0/"{assets,gtk.css,gtk-dark.css} "$HOME/.config/gtk-4.0/"

sudo dnf install kvantum
mkdir -p $HOME/.config/Kvantum
unzip -o $DIRECTORY/plasma6macos-kvantum-config -d $HOME/.config/Kvantum

cd $DIRECTORY
curl -L -o darkly-0.5.21.fc42.x86_64.rpm https://github.com/Bali10050/Darkly/releases/download/v0.5.21/darkly-0.5.21.fc42.x86_64.rpm
sudo dnf install -y darkly-0.5.21.fc42.x86_64.rpm
cd ..

mkdir -p $HOME/.local/share/icons
unzip -o $DIRECTORY/plasma6macos-icons.zip -d $HOME/.local/share/icons

mkdir -p $HOME/.icons
unzip -o $DIRECTORY/plasma6macos-cursors.zip -d $HOME/.icons

unzip -o $DIRECTORY/plasma6macos-fonts.zip -d $HOME/.local/share
ls -al ~/.local/share/fonts

sudo unzip -o $DIRECTORY/plasma6macos-wallpapers.zip -d /usr/share/wallpapers/
ls -al /usr/share/wallpapers/Plasma-Tahoe

unzip -o $DIRECTORY/plasma6macos-plasmoids.zip -d $HOME/.local/share/plasma

unzip -o $DIRECTORY/plasma6macos-kwin-effects.zip -d $HOME/.local/share/
ls -al $HOME/.local/share/kwin

sudo unzip -o $DIRECTORY/plasma6macos-sddm.zip -d /
ls -al /usr/share/sddm/themes/

sudo dnf install -y plymouth plymouth-theme-script
sudo unzip -o $DIRECTORY/plasma6macos-plymouth-config.zip -d /
sudo rm -rf /plasmalogin.conf /sddm.conf /sddm.conf.d /tahoe-sddm /tahoe-sddm-dark /macOS
sudo plymouth-set-default-theme -R macOS

sudo dnf config-manager addrepo --from-repofile=https://download.opensuse.org/repositories/home:manuelschneid3r/Fedora_42/home:manuelschneid3r.repo
sudo dnf install albert -y 

unzip -o $DIRECTORY/plasma6macos-albertlauncher-config.zip -d $HOME
ls -al $HOME/.config/albert
sudo unzip -o $DIRECTORY/plasma6macos-albertlauncher-theme.zip -d /
ls -al /usr/share/albert/widgetsboxmodel/themes/
ls -al /usr/share/albert/widgetsboxmodel-ng/themes/

unzip -o $DIRECTORY/plasma6macos-kde-config.zip -d $HOME

kquitapp6 plasmashell
unzip -o $DIRECTORY/plasma6macos-kde-config.zip -d $HOME
if [[ -x "$SCRIPT_DIR/fix-dolphin-background.sh" ]]; then
    "$SCRIPT_DIR/fix-dolphin-background.sh"
fi
kstart plasmashell &>/dev/null &

qdbus6-qt6 org.kde.Shutdown /Shutdown org.kde.Shutdown.logout