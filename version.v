module vcss

import v.vmod

// version returns the project version from v.mod.
pub fn version() string {
	m := vmod.decode(@VMOD_FILE) or { vmod.Manifest{} }
	if m.version == '' {
		return '0.1.0'
	}
	return m.version
}
