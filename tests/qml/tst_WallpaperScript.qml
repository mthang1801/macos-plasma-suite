import QtQuick
import QtTest
import "WallpaperScript.js" as Script

// The script with which a theme switch changes the wallpaper, on desktops as Plasma's scripts see them.
TestCase {
    name: "WallpaperScript"

    readonly property string themes: "file:///usr/share/wallpapers/Plasma-Tahoe/contents/"
    readonly property string light: themes + "images/3840x2160.jpg"
    readonly property string dark: themes + "images_dark/3840x2160.jpg"

    function desktop(plugin, image) {
        return {
            wallpaperPlugin: plugin, currentConfigGroup: [], image: image, written: 0,
            readConfig: function(key) {
                compare(this.currentConfigGroup, ["Wallpaper", "org.kde.image", "General"]);
                compare(key, "Image");
                return this.image;
            },
            writeConfig: function(key, value) {
                compare(this.currentConfigGroup, ["Wallpaper", "org.kde.image", "General"]);
                compare(key, "Image");
                this.image = value;
                this.written += 1;
            },
            reloadConfig: function() {}
        };
    }

    // The images afterwards, and the number that the script says.
    function run(desktops) {
        const said = [];
        Script.run(function() { return desktops; }, function(text) { said.push(text); }, light);
        compare(said.length, 1);
        return said[0];
    }

    function test_the_pair_follows_the_theme() {
        const all = [desktop("org.kde.image", dark), desktop("org.kde.image", dark.replace("file://", ""))];
        compare(run(all), "__WALLPAPER__|2");
        compare(all.map(d => d.image), [light, light]);
    }

    function test_a_picture_of_ones_own_stays_data() {
        return [
            { tag: "own", plugin: "org.kde.image", image: "file:///home/me/Pictures/macOS-Big-Sur.jpg" },
            { tag: "named alike", plugin: "org.kde.image", image: "file:///home/me/Plasma-Tahoe.jpg" },
            { tag: "another package", plugin: "org.kde.image", image: "file:///usr/share/wallpapers/Mountain/" },
            { tag: "the default", plugin: "org.kde.image", image: "" },
            { tag: "none", plugin: "org.kde.image", image: undefined },
            { tag: "another kind", plugin: "org.kde.slideshow", image: dark }
        ];
    }

    function test_a_picture_of_ones_own_stays(data) {
        const own = desktop(data.plugin, data.image);
        compare(run([own]), "__WALLPAPER__|0");
        compare(own.image, data.image);
        compare(own.written, 0);
        compare(own.wallpaperPlugin, data.plugin);
    }

    function test_each_desktop_for_itself() {
        const own = desktop("org.kde.image", "file:///home/me/a.jpg");
        const theirs = desktop("org.kde.image", dark);
        compare(run([own, theirs]), "__WALLPAPER__|1");
        compare([own.image, theirs.image], ["file:///home/me/a.jpg", light]);
    }
}
