import QtQuick

QtObject {
    property string text
    property string icon
    property bool checked
    property bool enabled: true
    property bool danger
    // A rule, a note under the entries, or the line that states what is so.
    property bool separator
    property bool note
    property bool status
    signal triggered()
}
