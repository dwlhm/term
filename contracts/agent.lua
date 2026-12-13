-- contracts/agent.lua · allow harus lengkap, field kosong ditolak
-- Pakai: termctl new --contract contracts/agent.lua --as claude -- claude
-- guests: nama yang boleh diberikan ke sesi yang dibuat dari dalamnya.
return term.contract {
  guests = { "claude", "codex" },
  allow = {
    spawn = { max = 8, expiry = "8h" },
    act = { sessions = "own", expiry = "8h" },
    observe = { sessions = "any", expiry = "8h" },
    shape = { sessions = "own", expiry = "8h" },
  }, -- kill nggak disebut: ditolak
}
