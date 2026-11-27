module main

import os
import vcsscli

fn main() {
	exit(vcsscli.run(os.args))
}
