export type Account = { name: string; label: string }
// a bar above the prompt: what is going on, and how far along the whole transfer is (0 to 100)
export type TransferProgress = { label: string; percent: number } | null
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
