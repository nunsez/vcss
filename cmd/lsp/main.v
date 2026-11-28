module main

import langserver
import vcss

fn main() {
	langserver.run(vcss.version())
}
