const ds = desktops();
for (let i = 0; i < ds.length; ++i) {
    ds[i].wallpaperPlugin = "org.kde.image";
    ds[i].currentConfigGroup = ["Wallpaper", "org.kde.image", "General"];
    ds[i].writeConfig("Image", @URL@);
    try { ds[i].reloadConfig(); } catch (e) {}
}
