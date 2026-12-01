module vcss

// version is kept in sync with v.mod by scripts/check_versions.vsh.
const project_version = '0.1.0'

// version returns the project version.
pub fn version() string {
	return project_version
}
