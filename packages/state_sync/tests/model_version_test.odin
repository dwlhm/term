package state_sync_tests

// Contract test for state sync model version compatibility (0.1.0 vs 0.2.0).

import "core:testing"
import ss ".."

@(test)
test_s2a_model_version_compatibility :: proc(t: ^testing.T) {
	v010 := ss.Model_Version{0, 1, 0}
	v020 := ss.Model_Version{0, 2, 0}
	v021 := ss.Model_Version{0, 2, 1}
	testing.expect(t, !ss.model_compatible(v010, v020), "0.1.0 vs 0.2.0 must be incompatible")
	testing.expect(t, !ss.model_compatible(v020, v010), "0.2.0 vs 0.1.0 must be incompatible")
	testing.expect(t, ss.model_compatible(v020, v021), "0.2.0 vs 0.2.1 must be compatible (same minor)")
}
