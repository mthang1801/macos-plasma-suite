package broker

import (
	"os"
	"regexp"
	"strings"
	"testing"
)

const desktopName = "com.macosglass.IslandAI1"

// The helper and the tab find each other by one name, written once on either
// side: Name here and AiBus.js there.
func TestNamesAgree(t *testing.T) {
	if Name != desktopName {
		t.Fatal("Name is", Name)
	}
	bus, err := os.ReadFile("../../ui/AiBus.js")
	if err != nil {
		t.Fatal(err)
	}
	found := regexp.MustCompile(`(?m)^var name = "([^"]*)"$`).FindAllSubmatch(bus, -1)
	if len(found) != 1 || string(found[0][1]) != Name {
		t.Fatalf("AiBus.js names %q, want %q once", found, Name)
	}
	if !strings.Contains(string(bus), "\nvar errorPrefix = name + \".Error.\"\n") {
		t.Fatal("AiBus.js does not make the error names from the name")
	}
	list, err := os.ReadFile("../../ui/files.txt")
	if err != nil {
		t.Fatal(err)
	}
	listed := false
	for _, file := range strings.Fields(string(list)) {
		data, err := os.ReadFile("../../ui/" + file)
		if err != nil {
			t.Fatal(err)
		}
		if file == "AiBus.js" {
			listed = true
		} else if strings.Contains(string(data), Name) {
			t.Error(file, "writes the name itself")
		}
		if strings.Contains(string(data), "org."+"example") {
			t.Error(file, "still has a name of the trial")
		}
	}
	if !listed {
		t.Error("AiBus.js is not a file of the tab")
	}
}

// An error of the helper is told from one of the bus by its prefix.
func TestErrorNames(t *testing.T) {
	r := newCLIRig(t, newScriptAgent(t), "")
	_, derr := r.tr.Dispatch(":1.ui", "no such request")
	if derr == nil || derr.Name != desktopName+".Error.InvalidAction" {
		t.Fatal(derr)
	}
}

// The tab is the desktop's and the VM's: what only the trial has to say comes
// from the trial's side.
func TestTabSaysNothingOfTheTrial(t *testing.T) {
	list, err := os.ReadFile("../../ui/files.txt")
	if err != nil {
		t.Fatal(err)
	}
	for _, file := range strings.Fields(string(list)) {
		data, err := os.ReadFile("../../ui/" + file)
		if err != nil {
			t.Fatal(err)
		}
		for _, words := range []string{"lượt thử", "máy ảo", "Konsole", "Firefox"} {
			if strings.Contains(string(data), words) {
				t.Error(file, "says", words)
			}
		}
	}
}
