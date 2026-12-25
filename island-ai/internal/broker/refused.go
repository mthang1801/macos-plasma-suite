package broker

// Refused is what Config.Start returns when it will not start a CLI, with what
// to say of it. It is not the death of one. It takes effect with
// Config.ReleaseAfter, where a later start is possible.
type Refused struct {
	Word    string // fixed, for the log and the tab
	Notice  string // for the page
	Lock    bool   // no other start until the owner asks with "retry"
	Version string // of the agy that failed its check
}

func (r *Refused) Error() string { return r.Word }
