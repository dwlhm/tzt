package tzt

import "core:fmt"
import "core:os"
import "core:sys/posix"
import "tzt:editor"
import "tzt:features/all"
import "tzt:host"
import "tzt:picture"

USAGE :: "usage: tzt [file or directory]\n       tzt --version"

// The git tag is the version; scripts/package.sh passes it on for a release.
VERSION :: #config(TZT_VERSION, "dev")

main :: proc() {
	ignore := posix.sigaction_t{sa_handler = auto_cast posix.SIG_IGN}
	posix.sigaction(.SIGPIPE, &ignore, nil)
	if len(os.args) > 2 && os.args[1] == picture.FLAG do os.exit(picture.serve(os.args[1:]))
	if len(os.args) > 2 || len(os.args) == 2 && (os.args[1] == "--help" || os.args[1] == "-h") {
		fmt.eprintln(USAGE)
		os.exit(0 if len(os.args) == 2 else 2)
	}
	if len(os.args) == 2 && os.args[1] == "--version" {
		fmt.println("tzt", VERSION)
		return
	}
	e: editor.Editor
	if !editor.init(&e) {
		fmt.eprintln("tzt: could not start")
		os.exit(1)
	}
	features := all.add(&e)
	all.begin(features, named = len(os.args) == 2)
	if len(os.args) == 2 do editor.open(&e, os.args[1])

	// The process ends here, so a job that hangs on a dead disk is left behind.
	how := host.run(&e)
	editor.abandon(&e)
	switch how {
	case .Done:
		if problem := all.leave(features); problem != "" do fmt.eprintln("tzt:", problem)
	case .No_Terminal:
		fmt.eprintln("tzt: needs a terminal")
		os.exit(1)
	case .Hung_Up:
		all.recover(&e) // first: it holds what nothing else does
		if problem := all.leave(features); problem != "" do fmt.eprintln("tzt:", problem)
		os.exit(1)
	}
}
