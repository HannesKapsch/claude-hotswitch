export type Account = { name: string; label: string }
// a bar above the prompt; max 0: running with no known end
export type TransferProgress = { label: string; value: number; max: number } | null
export type Accounts = { active: string; locale: string; accounts: Account[] }

declare module 'claude-code' {
  interface PluginState {
    'hotswitch': {
      accounts: Shaped<Accounts>
      status: Shaped<string>
      who: Shaped<string>
      open: Shaped<boolean>
      confirmRemove: Shaped<string>
      progress: Shaped<TransferProgress>
    }
  }
}
