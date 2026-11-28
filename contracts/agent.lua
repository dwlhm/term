-- contracts/agent.lua · allow harus lengkap, field kosong ditolak
return term.contract {
  guests = { "claude", "codex" },
  allow = {
    spawn = { max = 8, expiry = "8h" },
    act = { sessions = "own", expiry = "8h" },
    observe = { sessions = "any", expiry = "8h" },
    message = { sessions = "own", expiry = "8h" },
  }, -- kill nggak disebut: ditolak
}
