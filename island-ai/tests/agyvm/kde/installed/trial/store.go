package main

// A small password store, used only where the guest's KWallet cannot be opened
// (and by the rehearsal). One collection, never locked, plain sessions.

import (
	"errors"
	"sync"

	"github.com/godbus/dbus/v5"
)

const (
	itemApp   = "island-fake-agy" // the stand-in agy looks for this item
	itemIface = "org.freedesktop.Secret.Item"
)

type secret struct {
	Session     dbus.ObjectPath
	Parameters  []byte
	Value       []byte
	ContentType string
}

type fakeStore struct {
	bus   *dbus.Conn
	mu    sync.Mutex
	items map[dbus.ObjectPath]map[string]string
}

func (s *fakeStore) OpenSession(string, dbus.Variant) (dbus.Variant, dbus.ObjectPath, *dbus.Error) {
	return dbus.MakeVariant(""), storePath + "/session/plain", nil
}

func (s *fakeStore) SearchItems(want map[string]string) ([]dbus.ObjectPath, []dbus.ObjectPath, *dbus.Error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	found := []dbus.ObjectPath{}
	for path, attributes := range s.items {
		if attributes["app"] == want["app"] {
			found = append(found, path)
		}
	}
	return found, []dbus.ObjectPath{}, nil
}

func (s *fakeStore) CreateItem(properties map[string]dbus.Variant, _ secret, _ bool) (dbus.ObjectPath, dbus.ObjectPath, *dbus.Error) {
	attributes, _ := properties[itemIface+".Attributes"].Value().(map[string]string)
	s.mu.Lock()
	defer s.mu.Unlock()
	path := storePath + "/collection/trial/" + dbus.ObjectPath("i1")
	s.items[path] = attributes
	err := s.bus.ExportMethodTable(map[string]any{"Delete": func() (dbus.ObjectPath, *dbus.Error) {
		s.mu.Lock()
		defer s.mu.Unlock()
		delete(s.items, path)
		return "/", nil
	}}, path, itemIface)
	if err != nil {
		return "/", "/", dbus.MakeFailedError(err)
	}
	return path, "/", nil
}

func (s *fakeStore) Get(string, string) (dbus.Variant, *dbus.Error) {
	return dbus.MakeVariant(false), nil // "Locked"
}

func newStore(bus *dbus.Conn) (*fakeStore, error) {
	s := &fakeStore{bus: bus, items: map[dbus.ObjectPath]map[string]string{}}
	alias := storePath + "/aliases/default"
	for _, export := range []struct {
		methods map[string]any
		path    dbus.ObjectPath
		iface   string
	}{
		{map[string]any{"OpenSession": s.OpenSession, "SearchItems": s.SearchItems}, storePath, "org.freedesktop.Secret.Service"},
		{map[string]any{"CreateItem": s.CreateItem}, alias, "org.freedesktop.Secret.Collection"},
		{map[string]any{"Get": s.Get}, alias, "org.freedesktop.DBus.Properties"},
	} {
		if err := bus.ExportMethodTable(export.methods, export.path, export.iface); err != nil {
			return nil, err
		}
	}
	if r, err := bus.RequestName(storeName, dbus.NameFlagDoNotQueue); err != nil || r != dbus.RequestNameReplyPrimaryOwner {
		return nil, errors.New("the password store's name is taken")
	}
	return s, nil
}

// signInItem stores or clears the item that the stand-in agy takes for its
// sign-in, through whatever store holds the name.
func signInItem(bus *dbus.Conn, store bool) error {
	service := bus.Object(storeName, storePath)
	if !store {
		var unlocked, locked []dbus.ObjectPath
		if err := service.Call("org.freedesktop.Secret.Service.SearchItems", 0, map[string]string{"app": itemApp}).Store(&unlocked, &locked); err != nil {
			return err
		}
		for _, item := range append(unlocked, locked...) {
			if err := bus.Object(storeName, item).Call(itemIface+".Delete", 0).Err; err != nil {
				return err
			}
		}
		return nil
	}
	var ignored dbus.Variant
	var session, item, prompt dbus.ObjectPath
	if err := service.Call("org.freedesktop.Secret.Service.OpenSession", 0, "plain", dbus.MakeVariant("")).Store(&ignored, &session); err != nil {
		return err
	}
	properties := map[string]dbus.Variant{
		itemIface + ".Label":      dbus.MakeVariant("fake agy"),
		itemIface + ".Attributes": dbus.MakeVariant(map[string]string{"app": itemApp}),
	}
	err := bus.Object(storeName, storePath+"/aliases/default").Call("org.freedesktop.Secret.Collection.CreateItem", 0, properties,
		secret{session, []byte{}, []byte("not a real token"), "text/plain"}, true).Store(&item, &prompt)
	if err == nil && prompt != "/" {
		err = errors.New("the store asks first")
	}
	return err
}
