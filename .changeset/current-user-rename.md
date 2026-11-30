---
"better-supabase": minor
---

`bsb.bootstrap()` is now `bsb.currentUser()`: it returns the signed-in user with their session state, authorization version and the app function's data. This is a breaking rename with no alias. The SQL wrappers (`bootstrap_<rpc>`) and the sessions block's `bootstrap` option keep their names for now.

| Old                                                                                 | New                                                                                       |
| ----------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------- |
| `bsb.bootstrap(options)`                                                            | `bsb.currentUser(options)`                                                                |
| `Bootstrap`, `UserBootstrap`                                                        | `CurrentUser`, `SignedInCurrentUser`                                                      |
| `BootstrapOptions`, `BootstrapCallOptions`                                          | `CurrentUserOptions`, `CurrentUserCallOptions`                                            |
| `BootstrapPermissions`, `expandBootstrapPermissions`, `compactBootstrapPermissions` | `CurrentUserPermissions`, `expandCurrentUserPermissions`, `compactCurrentUserPermissions` |
| `ExpoBootstrapOptions`                                                              | `ExpoCurrentUserOptions`                                                                  |
