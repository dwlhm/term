package term

// Shared modal chrome (Command Center, quit and takeover confirmations):
// re-exports modal animation primitives from packages/ui/components.

import comp "../../../packages/ui/components"

chrome_modal_ease :: comp.modal_ease

Modal_Anim :: comp.Modal_Anim

modal_anim_open :: comp.modal_anim_open
modal_anim_close :: comp.modal_anim_close
modal_anim_update :: comp.modal_anim_update
modal_anim_shown :: comp.modal_anim_shown
