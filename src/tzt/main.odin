package tzt

import "core:fmt"
import "core:os"
import "core:sys/posix"
import "tzt:editor"
import "tzt:features/all"
import "tzt:host"

USAGE :: "usage: tzt [file or directory]"

main :: proc() {
	ignore := posix.sigaction_t{sa_handler = auto_cast posix.SIG_IGN}
	posix.sigaction(.SIGPIPE, &ignore, nil)
	if len(os.args) > 2 || len(os.args) == 2 && (os.args[1] == "--help" || os.args[1] == "-h") {
		fmt.eprintln(USAGE)
		os.exit(0 if len(os.args) == 2 else 2)
	}
	e: editor.Editor
	if !editor.init(&e) {
		fmt.eprintln("tzt: could not start")
		os.exit(1)
	}
	all.add(&e)
	if len(os.args) == 2 do editor.open(&e, os.args[1])

	// The process ends here, so a job that hangs on a dead disk is left behind.
	switch host.run(&e) {
	case .Done:
	case .No_Terminal:
		fmt.eprintln("tzt: needs a terminal")
		os.exit(1)
	case .Hung_Up:
		all.recover(&e)
		os.exit(1)
	}
}
