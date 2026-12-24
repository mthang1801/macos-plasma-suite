// Only a desktop that shows one of the pair gets the other: a picture of the user's own stays.
const all = desktops();
let changed = 0;
for (let i = 0; i < all.length; ++i) {
    const desktop = all[i];
    if (String(desktop.wallpaperPlugin) !== "org.kde.image") continue;
    desktop.currentConfigGroup = ["Wallpaper", "org.kde.image", "General"];
    if (!/\/wallpapers\/Plasma-Tahoe(\/|$)/.test(String(desktop.readConfig("Image")))) continue;
    desktop.writeConfig("Image", @URL@);
    try { desktop.reloadConfig(); } catch (e) {}
    changed += 1;
}
print("__WALLPAPER__|" + changed);
