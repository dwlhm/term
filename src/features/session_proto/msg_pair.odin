package feature_session_proto

// Local E2E pairing (Kompas v3, FM-4): the owner starts a pairing on a
// session, the core prints its public key as OSC 8401 into that session's PTY,
// and the remote guest answers with its own key over the same in-band channel.
// The core derives the six-digit code from both public keys and shows it to
// the owner, who confirms it on the out-of-band terminal. No secret ever
// travels through the PTY.

MSG_PAIR_START   :: u8(125) // Pair_Start_Request → Pair_Result | FAIL
MSG_PAIR_CODE    :: u8(126) // notice: Pair_Code_Notice
MSG_PAIR_CONFIRM :: u8(127) // Pair_Confirm_Request → Pair_Result | FAIL
MSG_PAIR_RESULT  :: u8(128) // Pair_Result

PAIR_NAME_MAX    :: 64
PAIR_CODE_DIGITS :: 6

Pair_Start_Request :: struct {
	session: u32,
	name:    string,
}

Pair_Code_Notice :: struct {
	session: u32,
	name:    string,
	code:    [PAIR_CODE_DIGITS]u8,
}

Pair_Confirm_Request :: struct {
	session: u32,
	ok:      bool,
	code:    [PAIR_CODE_DIGITS]u8, // the code the owner was shown (E-I7)
}

Pair_Result :: struct {
	session:       u32,
	name:          string,
	ok:            bool,
	remote_public: [32]u8,
	local_public:  [32]u8,
	local_private: [32]u8,
}
