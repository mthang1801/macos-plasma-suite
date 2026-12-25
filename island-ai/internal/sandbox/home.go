package sandbox

import (
	"os"
	"path/filepath"
	"strings"

	"golang.org/x/sys/unix"
)

// CheckHome makes the CLI's home if it is not there and checks it before a
// start, when nothing in a sandbox is using it. What the CLI may have left there
// is put right rather than held against the owner: folders are opened to their
// owner again, rights of anyone else are taken away, and a link that leads out
// or goes round is removed (never followed for that). It refuses only what it
// cannot put right: something of another user's, or a file that has a further
// name outside the home, which shows as more names than were found inside. It
// holds as much as it holds, as deep as it is. Names of files are never
// reported.
func CheckHome(dir string) error {
	if !filepath.IsAbs(dir) {
		return errUnsafe
	}
	if err := os.MkdirAll(filepath.Dir(dir), 0700); err != nil {
		return err
	}
	if err := private(dir); err != nil {
		return err
	}
	at, err := unix.Open(dir, unix.O_RDONLY|unix.O_DIRECTORY|unix.O_NOFOLLOW|unix.O_CLOEXEC, 0)
	if err != nil {
		return err
	}
	// One folder is open at a time: up again is "..".
	defer func() { unix.Close(at) }()
	// Files with several names: how many are still not found here.
	names := map[inode]uint64{}
	var below [][]string // for each folder on the way down, those still to see
	for {
		folders, err := checkFolder(at, len(below), names)
		if err != nil {
			return err
		}
		below = append(below, folders)
		for len(below[len(below)-1]) == 0 {
			below = below[:len(below)-1]
			if len(below) == 0 {
				for _, missing := range names {
					if missing != 0 {
						return errUnsafe // a name of it is elsewhere
					}
				}
				return nil
			}
			if err := step(&at, "..", unix.O_RDONLY); err != nil {
				return err
			}
		}
		left := below[len(below)-1]
		below[len(below)-1] = left[1:]
		if err := step(&at, left[0], unix.O_RDONLY); err != nil {
			return err
		}
	}
}

type inode struct{ dev, ino uint64 }

// step moves at to the folder name in it, which is not a link.
func step(at *int, name string, flags int) error {
	next, err := unix.Openat(*at, name, flags|unix.O_DIRECTORY|unix.O_NOFOLLOW|unix.O_CLOEXEC, 0)
	if err != nil {
		return err
	}
	unix.Close(*at)
	*at = next
	return nil
}

// ownEntry is what name in the folder at is, itself if it is a link. A folder is
// given its owner's rights and no others before anyone goes into it.
func ownEntry(at int, name string) (st unix.Stat_t, err error) {
	if err = unix.Fstatat(at, name, &st, unix.AT_SYMLINK_NOFOLLOW); err != nil {
		return st, err
	}
	if int(st.Uid) != os.Getuid() {
		return st, errUnsafe
	}
	if st.Mode&unix.S_IFMT == unix.S_IFDIR && st.Mode&0777 != 0700 {
		err = unix.Fchmodat(at, name, 0700, 0)
	}
	return st, err
}

// checkFolder checks what is in the folder at, depth folders below the home,
// and returns the folders in it.
func checkFolder(at, depth int, names map[inode]uint64) (folders []string, err error) {
	list, err := unix.Openat(at, ".", unix.O_RDONLY|unix.O_DIRECTORY|unix.O_CLOEXEC, 0)
	if err != nil {
		return nil, err
	}
	f := os.NewFile(uintptr(list), "home")
	entries, err := f.Readdirnames(-1)
	f.Close()
	if err != nil {
		return nil, err
	}
	for _, name := range entries {
		st, err := ownEntry(at, name)
		if err != nil {
			return nil, err
		}
		switch st.Mode & unix.S_IFMT {
		case unix.S_IFDIR:
			folders = append(folders, name)
		case unix.S_IFLNK:
			stays, err := staysInside(at, depth, name)
			if err == nil && !stays {
				err = unix.Unlinkat(at, name, 0)
			}
			if err != nil {
				return nil, err
			}
		default:
			if st.Mode&0077 != 0 {
				if err := unix.Fchmodat(at, name, st.Mode&0700, 0); err != nil {
					return nil, err
				}
			}
			if st.Nlink > 1 {
				file := inode{uint64(st.Dev), st.Ino}
				if _, seen := names[file]; !seen {
					names[file] = uint64(st.Nlink)
				}
				names[file]--
			}
		}
	}
	return folders, nil
}

// staysInside follows the link name in the folder at, depth folders below the
// home, the way the sandbox would, where the home is InnerHome, and reports
// whether it never leaves and comes to an end.
func staysInside(at, depth int, name string) (bool, error) {
	at, err := unix.Openat(at, ".", unix.O_PATH|unix.O_DIRECTORY|unix.O_CLOEXEC, 0)
	if err != nil {
		return false, err
	}
	defer func() { unix.Close(at) }()
	missing := 0 // names walked past the last folder that is there
	target := make([]byte, unix.PathMax)
	for links, todo := 0, []string{name}; len(todo) > 0; {
		name, todo = todo[0], todo[1:]
		switch {
		case name == "" || name == ".":
		case name == "..":
			if missing > 0 {
				missing--
				continue
			}
			if depth == 0 {
				return false, nil
			}
			if err := step(&at, "..", unix.O_PATH); err != nil {
				return false, err
			}
			depth--
		case missing > 0:
			missing++
		default:
			st, err := ownEntry(at, name)
			switch {
			case err == unix.ENOENT || err == unix.ENAMETOOLONG:
				missing++ // what is not there yet leads nowhere
			case err != nil:
				return false, err
			case st.Mode&unix.S_IFMT == unix.S_IFDIR:
				if err := step(&at, name, unix.O_PATH); err != nil {
					return false, err
				}
				depth++
			case st.Mode&unix.S_IFMT != unix.S_IFLNK:
				missing++
			default:
				n, err := unix.Readlinkat(at, name, target)
				if err != nil {
					return false, err
				}
				if links++; links > 40 {
					return false, nil // round and round
				}
				path := string(target[:n])
				if filepath.IsAbs(path) {
					rest, ok := strings.CutPrefix(path, InnerHome)
					if !ok || rest != "" && rest[0] != '/' {
						return false, nil
					}
					for ; depth > 0; depth-- {
						if err := step(&at, "..", unix.O_PATH); err != nil {
							return false, err
						}
					}
					path = rest
				}
				todo = append(strings.Split(path, "/"), todo...)
			}
		}
	}
	return true, nil
}
