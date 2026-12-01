/// How long an add-server or password form waits on a sign-in before it says it timed out. A
/// server on the network answers a sign-in in well under a second. A NAS waking its disks can take
/// longer, and the user's second try then finds it awake.
nonisolated let signInTimeLimit: Duration = .seconds(10)
