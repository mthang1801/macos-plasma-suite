package history

import (
	"bufio"
	"bytes"
	"errors"
	"io"
	"maps"
	"slices"

	"golang.org/x/sys/unix"
)

// Named is a conversation and the CLI session it names.
type Named struct {
	Chat    string
	Session Session
}

// Sessions tells the CLI session that each of chats names, or every
// conversation if all is set, leaving out those that name none or are not
// there. unknown reports one that could not be read, and so may name one. No
// text is decoded for it: a deletion does not wait.
func (s *Store) Sessions(chats []string, all bool) (found []Named, unknown bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.ready() != nil {
		return nil, true
	}
	if all {
		chats = slices.Collect(maps.Keys(s.entries))
		names, err := dirNames(s.chats)
		unknown = err != nil
		for _, name := range names {
			if id, ok := chatID(name); ok {
				chats = append(chats, id)
			}
		}
		slices.Sort(chats)
		chats = slices.Compact(chats)
	}
	for _, id := range chats {
		session, err := s.sessionOf(id)
		switch {
		case errors.Is(err, ErrNotFound):
		case err != nil:
			unknown = true
		case session.ACP != "":
			found = append(found, Named{id, session})
		}
	}
	return found, unknown
}

var sessionMark = []byte(`"type":"session"`)

// sessionOf is Session without the decoding of the other lines.
func (s *Store) sessionOf(chat string) (session Session, err error) {
	e, err := s.entryOf(chat)
	if err != nil {
		return session, err
	}
	if e.loaded {
		return e.session, nil
	}
	f, st, err := s.openChat(chat, unix.O_RDONLY)
	if err != nil {
		return session, err
	}
	defer f.Close()
	r := bufio.NewReaderSize(io.NewSectionReader(f, 0, st.Size), 32<<10)
	var buf []byte
	named := false
	for {
		line, _, long, complete, err := nextLine(r, buf)
		if err != nil {
			return session, wrap(err)
		}
		if !complete {
			break
		}
		buf = line
		if long || !bytes.Contains(line, sessionMark) {
			continue
		}
		if v, ok := decode(line); ok && v.Type == "session" {
			session, named = Session{Worker: v.Worker, ACP: v.ACP}, true
		}
	}
	if !named && e.Damaged {
		return session, ErrDamaged // the line that named one may be the damaged one
	}
	return session, nil
}
