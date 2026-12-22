package folders

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode"
	"unicode/utf8"

	"golang.org/x/sys/unix"
)

var (
	// ErrLimit is returned when adding a folder beyond the maximum allowed count.
	ErrLimit = errors.New("folders: folder limit reached")
	// ErrRejected is returned when a folder path is not allowed.
	ErrRejected = errors.New("folders: folder rejected")
	// ErrExists is returned when a folder is already in the set.
	ErrExists = errors.New("folders: folder already added")
	// ErrNotFound is returned when a folder ID or relative path cannot be opened.
	ErrNotFound = errors.New("folders: file not found")
)

const (
	maxFolders    = 8
	maxResults    = 20
	maxEntries    = 50_000
	maxDepth      = 12
	indexTTL      = 60 * time.Second
	readDirBatch  = 256
	ctxCheckEvery = 64

	dirOpenFlags  = os.O_RDONLY | syscall.O_NOFOLLOW | syscall.O_CLOEXEC | syscall.O_NONBLOCK | syscall.O_DIRECTORY
	fileOpenFlags = os.O_RDONLY | syscall.O_NOFOLLOW | syscall.O_CLOEXEC | syscall.O_NONBLOCK
)

// Folder describes a user-added root directory without exposing its full path.
type Folder struct {
	ID   string
	Name string
}

// Match describes a single file returned by Search.
type Match struct {
	Folder string
	Rel    string
	Name   string
}

type folderEntry struct {
	id      string
	name    string
	root    *os.Root
	info    os.FileInfo
	refs    int
	removed bool
}

type indexEntry struct {
	folderID   string
	rel        string
	name       string
	foldedRel  string
	foldedName string
	modTime    int64
}

type index struct {
	builtAt time.Time
	entries []indexEntry
	partial bool
}

// Set holds user-added folders and caches a short-lived search index in memory.
// The zero value is ready for use and safe for concurrent calls.
type Set struct {
	mu      sync.Mutex
	folders []*folderEntry
	idx     *index
	gen     uint64
	now     func() time.Time
	after   func(time.Duration, func())
}

func (s *Set) clock() time.Time {
	if s.now != nil {
		return s.now()
	}
	return time.Now()
}

// expire frees an index after its lifetime even if nobody searches again.
func (s *Set) expire(idx *index) {
	after := s.after
	if after == nil {
		after = func(d time.Duration, f func()) { time.AfterFunc(d, f) }
	}
	after(indexTTL, func() {
		s.mu.Lock()
		if s.idx == idx {
			s.idx = nil
		}
		s.mu.Unlock()
	})
}

// Add registers a directory for @-mention search.
// It rejects relative paths, /, $HOME and its parents, non-directories, duplicates, and more than 8 folders.
func (s *Set) Add(path string) error {
	if path == "" || strings.IndexByte(path, 0) >= 0 || !filepath.IsAbs(path) {
		return ErrRejected
	}
	clean := filepath.Clean(path)
	if clean == "/" {
		return ErrRejected
	}

	root, err := os.OpenRoot(clean)
	if err != nil {
		return ErrRejected
	}
	fi, err := root.Stat(".")
	if err != nil || !fi.IsDir() {
		_ = root.Close()
		return ErrRejected
	}
	if sameAs("/", fi) {
		_ = root.Close()
		return ErrRejected
	}
	// Compare by identity, so that a symlink to a parent is caught as well.
	if home, err := os.UserHomeDir(); err == nil && filepath.IsAbs(home) {
		if real, err := filepath.EvalSymlinks(home); err == nil {
			home = real
		}
		for dir := filepath.Clean(home); dir != "/"; dir = filepath.Dir(dir) {
			if sameAs(dir, fi) {
				_ = root.Close()
				return ErrRejected
			}
		}
	}

	id, err := randomID()
	if err != nil {
		_ = root.Close()
		return err
	}
	name := cleanDisplay(filepath.Base(clean), "folder")

	s.mu.Lock()
	if len(s.folders) >= maxFolders {
		s.mu.Unlock()
		_ = root.Close()
		return ErrLimit
	}
	for _, f := range s.folders {
		if os.SameFile(f.info, fi) {
			s.mu.Unlock()
			_ = root.Close()
			return ErrExists
		}
	}
	s.folders = append(s.folders, &folderEntry{
		id:   id,
		name: name,
		root: root,
		info: fi,
	})
	s.idx = nil
	s.gen++
	s.mu.Unlock()
	return nil
}

// Remove deletes a folder by ID and drops the cached index immediately.
func (s *Set) Remove(id string) {
	var toClose *os.Root
	s.mu.Lock()
	for i, f := range s.folders {
		if f.id == id {
			copy(s.folders[i:], s.folders[i+1:])
			s.folders[len(s.folders)-1] = nil
			s.folders = s.folders[:len(s.folders)-1]
			f.removed = true
			if f.refs == 0 {
				toClose = f.root
			}
			s.idx = nil
			s.gen++
			break
		}
	}
	s.mu.Unlock()
	if toClose != nil {
		_ = toClose.Close()
	}
}

// List returns the currently added folders without exposing their filesystem paths.
func (s *Set) List() []Folder {
	s.mu.Lock()
	out := make([]Folder, len(s.folders))
	for i, f := range s.folders {
		out[i] = Folder{ID: f.id, Name: f.name}
	}
	s.mu.Unlock()
	return out
}

// Search matches query against indexed filenames and relative paths across all added folders.
// At most 20 matches are returned. An empty query returns the 20 most recently modified files.
func (s *Set) Search(ctx context.Context, query string) (matches []Match, partial bool) {
	if ctx == nil {
		ctx = context.Background()
	}
	if ctx.Err() != nil {
		return nil, false
	}

	s.mu.Lock()
	if len(s.folders) == 0 {
		s.idx = nil
		s.mu.Unlock()
		return nil, false
	}
	now := s.clock()
	if s.idx != nil {
		age := now.Sub(s.idx.builtAt)
		if age < 0 || age >= indexTTL {
			s.idx = nil
		}
	}
	idx := s.idx
	var snap []*folderEntry
	var gen uint64
	if idx == nil {
		snap = make([]*folderEntry, len(s.folders))
		for i, f := range s.folders {
			f.refs++
			snap[i] = f
		}
		gen = s.gen
	}
	s.mu.Unlock()

	if idx == nil {
		built, ok := buildIndex(ctx, snap, now)
		s.releaseFolders(snap)
		if !ok {
			return nil, false
		}
		if ctx.Err() == context.DeadlineExceeded {
			ctx = context.WithoutCancel(ctx) // Ranking is short.
		}
		s.mu.Lock()
		if s.gen == gen {
			s.idx = built
			s.expire(built)
		}
		s.mu.Unlock()
		idx = built
	}

	if ctx.Err() != nil {
		return nil, false
	}
	return rankEntries(ctx, idx, query)
}

// openBeneath opens rel below dir and fails on any link along the way. os.Root
// follows links that stay inside, which could lead to a hidden file.
func openBeneath(dir *os.File, rel string, flags int) (*os.File, error) {
	how := unix.OpenHow{Flags: uint64(flags), Resolve: unix.RESOLVE_BENEATH | unix.RESOLVE_NO_SYMLINKS}
	for {
		fd, err := unix.Openat2(int(dir.Fd()), rel, &how)
		if err == nil {
			return os.NewFile(uintptr(fd), rel), nil
		}
		if err != unix.EINTR && err != unix.EAGAIN {
			return nil, err
		}
	}
}

// Open opens a regular, allowed, non-hidden file strictly within the specified folder root.
func (s *Set) Open(id, rel string) (*os.File, error) {
	if id == "" || !isValidOpenRel(rel) {
		return nil, ErrNotFound
	}

	s.mu.Lock()
	var target *folderEntry
	for _, f := range s.folders {
		if f.id == id {
			f.refs++
			target = f
			break
		}
	}
	s.mu.Unlock()
	if target == nil {
		return nil, ErrNotFound
	}
	defer s.releaseFolders([]*folderEntry{target})

	top, err := target.root.Open(".")
	if err != nil {
		return nil, ErrNotFound
	}
	defer top.Close()
	f, err := openBeneath(top, rel, fileOpenFlags)
	if err != nil {
		return nil, ErrNotFound
	}
	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() {
		_ = f.Close()
		return nil, ErrNotFound
	}
	return f, nil
}

func (s *Set) releaseFolders(list []*folderEntry) {
	var toClose []*os.Root
	s.mu.Lock()
	for _, f := range list {
		f.refs--
		if f.removed && f.refs == 0 {
			toClose = append(toClose, f.root)
		}
	}
	s.mu.Unlock()
	for _, r := range toClose {
		_ = r.Close()
	}
}

type walkDir struct {
	rel   string
	depth int
}

func buildIndex(ctx context.Context, folders []*folderEntry, builtAt time.Time) (*index, bool) {
	idx := &index{builtAt: builtAt}
	// Out of time, keep what was found, so that the next search need not start again.
	stopped := func() (*index, bool) {
		if ctx.Err() != context.DeadlineExceeded {
			return nil, false
		}
		idx.partial = true
		return idx, true
	}
	visited := 0

	for _, f := range folders {
		if ctx.Err() != nil {
			return stopped()
		}
		top, err := f.root.Open(".")
		if err != nil {
			continue
		}
		defer top.Close()
		stack := []walkDir{{rel: ".", depth: 0}}
		for len(stack) > 0 {
			if ctx.Err() != nil {
				return stopped()
			}
			cur := stack[len(stack)-1]
			stack = stack[:len(stack)-1]

			df, err := openBeneath(top, cur.rel, dirOpenFlags)
			if err != nil {
				continue
			}

			done := false
			for !done {
				if ctx.Err() != nil {
					_ = df.Close()
					return stopped()
				}
				entries, readErr := df.ReadDir(readDirBatch)
				if ctx.Err() != nil {
					_ = df.Close()
					return stopped()
				}
				for i, de := range entries {
					if i%ctxCheckEvery == 0 && ctx.Err() != nil {
						_ = df.Close()
						return stopped()
					}
					if visited >= maxEntries {
						_ = df.Close()
						idx.partial = true
						return idx, true
					}
					visited++

					name := de.Name()
					if hasControlOrInvalidUTF8(name) {
						continue
					}
					typ := de.Type()
					if typ == fs.ModeSymlink {
						continue
					}

					rel := name
					if cur.rel != "." {
						rel = cur.rel + "/" + name
					}

					if typ == fs.ModeDir {
						if isHiddenDir(name) {
							continue
						}
						if cur.depth >= maxDepth {
							idx.partial = true
							continue
						}
						stack = append(stack, walkDir{rel: rel, depth: cur.depth + 1})
						continue
					}

					if typ != 0 && typ != fs.ModeIrregular {
						continue
					}
					if typ == 0 && (isHiddenName(name) || !isAllowedName(name)) {
						continue
					}

					fi, err := f.root.Lstat(rel)
					if err != nil {
						continue
					}
					if typ == fs.ModeIrregular && fi.IsDir() {
						if isHiddenDir(name) {
							continue
						}
						if cur.depth >= maxDepth {
							idx.partial = true
							continue
						}
						stack = append(stack, walkDir{rel: rel, depth: cur.depth + 1})
						continue
					}
					if !fi.Mode().IsRegular() || isHiddenName(name) || !isAllowedName(name) {
						continue
					}

					idx.entries = append(idx.entries, indexEntry{
						folderID:   f.id,
						rel:        rel,
						name:       name,
						foldedRel:  fold(rel),
						foldedName: fold(name),
						modTime:    fi.ModTime().UnixNano(),
					})
				}
				if readErr != nil {
					done = true
				}
			}
			_ = df.Close()
		}
	}
	return idx, true
}

type rankedItem struct {
	rank  int
	entry indexEntry
}

func betterRanked(a, b rankedItem) bool {
	if a.rank != b.rank {
		return a.rank < b.rank
	}
	if a.entry.modTime != b.entry.modTime {
		return a.entry.modTime > b.entry.modTime
	}
	if a.entry.foldedRel != b.entry.foldedRel {
		return a.entry.foldedRel < b.entry.foldedRel
	}
	return a.entry.folderID < b.entry.folderID
}

func rankEntries(ctx context.Context, idx *index, query string) ([]Match, bool) {
	q := fold(strings.TrimSpace(query))
	top := make([]rankedItem, 0, maxResults)

	for i, e := range idx.entries {
		if i&4095 == 0 && ctx.Err() != nil {
			return nil, false
		}
		var rank int
		if q != "" {
			switch {
			case strings.HasPrefix(e.foldedName, q):
				rank = 0
			case strings.Contains(e.foldedName, q):
				rank = 1
			case strings.Contains(e.foldedRel, q):
				rank = 2
			default:
				continue
			}
		}
		cand := rankedItem{rank: rank, entry: e}
		if len(top) == maxResults && !betterRanked(cand, top[maxResults-1]) {
			continue
		}
		if len(top) < maxResults {
			top = append(top, cand)
		} else {
			top[maxResults-1] = cand
		}
		for j := len(top) - 1; j > 0 && betterRanked(top[j], top[j-1]); j-- {
			top[j], top[j-1] = top[j-1], top[j]
		}
	}

	if len(top) == 0 {
		return nil, idx.partial
	}
	out := make([]Match, len(top))
	for i, r := range top {
		out[i] = Match{
			Folder: r.entry.folderID,
			Rel:    r.entry.rel,
			Name:   r.entry.name,
		}
	}
	return out, idx.partial
}

func sameAs(target string, fi os.FileInfo) bool {
	tfi, err := os.Stat(target)
	if err != nil {
		return false
	}
	return os.SameFile(tfi, fi)
}

func randomID() (string, error) {
	var b [16]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	return hex.EncodeToString(b[:]), nil
}

func hasControlOrInvalidUTF8(s string) bool {
	if !utf8.ValidString(s) {
		return true
	}
	for _, r := range s {
		if unicode.IsControl(r) {
			return true
		}
	}
	return false
}

func cleanDisplay(s, fallback string) string {
	if !utf8.ValidString(s) {
		s = strings.ToValidUTF8(s, "\uFFFD")
	}
	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		if !unicode.IsControl(r) {
			b.WriteRune(r)
		}
	}
	out := b.String()
	if out == "" {
		return fallback
	}
	return out
}

func isValidOpenRel(rel string) bool {
	if rel == "" || strings.HasPrefix(rel, "/") || hasControlOrInvalidUTF8(rel) {
		return false
	}
	parts := strings.Split(rel, "/")
	for i, part := range parts {
		if part == "" || part == "." || part == ".." {
			return false
		}
		if i < len(parts)-1 {
			if isHiddenDir(part) {
				return false
			}
		} else {
			if isHiddenName(part) || !isAllowedName(part) {
				return false
			}
		}
	}
	return true
}

func isHiddenDir(name string) bool {
	return name == "" || name[0] == '.' || strings.EqualFold(name, "node_modules")
}

func isHiddenName(name string) bool {
	if name == "" || name[0] == '.' {
		return true
	}
	lower := strings.ToLower(name)
	if lower == "node_modules" || lower == ".git" {
		return true
	}
	if strings.HasPrefix(lower, ".env") || strings.HasPrefix(lower, "id_") {
		return true
	}
	return strings.HasSuffix(lower, ".pem") || strings.HasSuffix(lower, ".key") || strings.HasSuffix(lower, ".kdbx")
}

func isAllowedName(name string) bool {
	dot := strings.LastIndexByte(name, '.')
	if dot < 0 {
		return allowedNoExt[strings.ToLower(name)]
	}
	if dot == 0 {
		return false
	}
	return allowedExts[strings.ToLower(name[dot:])]
}

var allowedExts = map[string]bool{
	".png":        true,
	".jpg":        true,
	".jpeg":       true,
	".pdf":        true,
	".txt":        true,
	".md":         true,
	".markdown":   true,
	".log":        true,
	".json":       true,
	".jsonc":      true,
	".jsonl":      true,
	".yaml":       true,
	".yml":        true,
	".toml":       true,
	".ini":        true,
	".conf":       true,
	".cfg":        true,
	".properties": true,
	".csv":        true,
	".tsv":        true,
	".xml":        true,
	".html":       true,
	".htm":        true,
	".css":        true,
	".scss":       true,
	".sass":       true,
	".less":       true,
	".js":         true,
	".mjs":        true,
	".cjs":        true,
	".ts":         true,
	".mts":        true,
	".cts":        true,
	".jsx":        true,
	".tsx":        true,
	".vue":        true,
	".svelte":     true,
	".qml":        true,
	".qmldir":     true,
	".qss":        true,
	".qrc":        true,
	".ui":         true,
	".py":         true,
	".pyi":        true,
	".go":         true,
	".mod":        true,
	".sum":        true,
	".rs":         true,
	".c":          true,
	".h":          true,
	".cc":         true,
	".cpp":        true,
	".cxx":        true,
	".hh":         true,
	".hpp":        true,
	".hxx":        true,
	".java":       true,
	".kt":         true,
	".kts":        true,
	".scala":      true,
	".swift":      true,
	".zig":        true,
	".nim":        true,
	".lua":        true,
	".rb":         true,
	".php":        true,
	".pl":         true,
	".pm":         true,
	".r":          true,
	".jl":         true,
	".hs":         true,
	".ml":         true,
	".mli":        true,
	".ex":         true,
	".exs":        true,
	".erl":        true,
	".clj":        true,
	".el":         true,
	".vim":        true,
	".cs":         true,
	".fs":         true,
	".dart":       true,
	".asm":        true,
	".s":          true,
	".sh":         true,
	".bash":       true,
	".zsh":        true,
	".fish":       true,
	".ps1":        true,
	".bat":        true,
	".cmd":        true,
	".sql":        true,
	".graphql":    true,
	".gql":        true,
	".proto":      true,
	".diff":       true,
	".patch":      true,
	".tex":        true,
	".bib":        true,
	".rst":        true,
	".adoc":       true,
	".org":        true,
	".cmake":      true,
	".mk":         true,
	".gradle":     true,
	".meson":      true,
	".nix":        true,
}

var allowedNoExt = map[string]bool{
	"makefile":      true,
	"gnumakefile":   true,
	"dockerfile":    true,
	"containerfile": true,
	"license":       true,
	"licence":       true,
	"copying":       true,
	"notice":        true,
	"readme":        true,
	"changelog":     true,
	"authors":       true,
	"contributing":  true,
	"todo":          true,
	"vagrantfile":   true,
	"justfile":      true,
	"procfile":      true,
	"rakefile":      true,
	"gemfile":       true,
	"codeowners":    true,
}

// fold decomposes Vietnamese precomposed letters, drops combining marks U+0300..U+036F,
// maps đ/Đ to d, and lowercases the result.
func fold(s string) string {
	ascii := true
	upper := false
	for i := range len(s) {
		c := s[i]
		if c >= utf8.RuneSelf {
			ascii = false
			break
		}
		if c >= 'A' && c <= 'Z' {
			upper = true
		}
	}
	if ascii {
		if !upper {
			return s
		}
		buf := []byte(s)
		for i, c := range buf {
			if c >= 'A' && c <= 'Z' {
				buf[i] = c + ('a' - 'A')
			}
		}
		return string(buf)
	}

	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		if r >= 0x0300 && r <= 0x036F {
			continue
		}
		b.WriteRune(foldRune(r))
	}
	return b.String()
}

func foldRune(r rune) rune {
	if r < utf8.RuneSelf {
		if r >= 'A' && r <= 'Z' {
			return r + ('a' - 'A')
		}
		return r
	}
	switch r {
	case 'à', 'á', 'ả', 'ã', 'ạ', 'À', 'Á', 'Ả', 'Ã', 'Ạ',
		'ă', 'ằ', 'ắ', 'ẳ', 'ẵ', 'ặ', 'Ă', 'Ằ', 'Ắ', 'Ẳ', 'Ẵ', 'Ặ',
		'â', 'ầ', 'ấ', 'ẩ', 'ẫ', 'ậ', 'Â', 'Ầ', 'Ấ', 'Ẩ', 'Ẫ', 'Ậ':
		return 'a'
	case 'đ', 'Đ':
		return 'd'
	case 'è', 'é', 'ẻ', 'ẽ', 'ẹ', 'È', 'É', 'Ẻ', 'Ẽ', 'Ẹ',
		'ê', 'ề', 'ế', 'ể', 'ễ', 'ệ', 'Ê', 'Ề', 'Ế', 'Ể', 'Ễ', 'Ệ':
		return 'e'
	case 'ì', 'í', 'ỉ', 'ĩ', 'ị', 'Ì', 'Í', 'Ỉ', 'Ĩ', 'Ị':
		return 'i'
	case 'ò', 'ó', 'ỏ', 'õ', 'ọ', 'Ò', 'Ó', 'Ỏ', 'Õ', 'Ọ',
		'ô', 'ồ', 'ố', 'ổ', 'ỗ', 'ộ', 'Ô', 'Ồ', 'Ố', 'Ổ', 'Ỗ', 'Ộ',
		'ơ', 'ờ', 'ớ', 'ở', 'ỡ', 'ợ', 'Ơ', 'Ờ', 'Ớ', 'Ở', 'Ỡ', 'Ợ':
		return 'o'
	case 'ù', 'ú', 'ủ', 'ũ', 'ụ', 'Ù', 'Ú', 'Ủ', 'Ũ', 'Ụ',
		'ư', 'ừ', 'ứ', 'ử', 'ữ', 'ự', 'Ư', 'Ừ', 'Ứ', 'Ử', 'Ữ', 'Ự':
		return 'u'
	case 'ỳ', 'ý', 'ỷ', 'ỹ', 'ỵ', 'Ỳ', 'Ý', 'Ỷ', 'Ỹ', 'Ỵ':
		return 'y'
	default:
		return unicode.ToLower(r)
	}
}
