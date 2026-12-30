# Spaces

Spaces allows you to connect a single Tidewave IDE tab to multiple web applications and manage multiple coding agents side-by-side. They may be different instances of the same application or even different applications altogether.

<img src="assets/spaces-idle.png" alt="Spaces, all idle" width="300px">

The agents themselves can start new spaces via the `new_space` tool. The agent can also give a prompt when creating a new space, allowing the agents to automate and distribute work.

## Use cases

You can use spaces to:

* Work with Git worktrees: ask your agent to "create a new worktree and run it in a new space". The agent will configure your application, set up a Git worktree, and start a new space automatically. You can swap spaces in the sidebar. If you use custom tools such as [worktrunk](https://worktrunk.dev/) to manage Git worktree, simply instruct your agent to use them in your AGENTS.md and they should take care of the rest

* Automate workflows: ask your agent to "get the five most recent issues from GitHub and start a new space in a worktree with their prompt pointing to each respective issue". You can also ask your coding agent to use a particular coding agent or model when it spawns new spaces

* Manage multiple containers: run your application within Docker (or similar container stacks) and manage them from the same Tidewave IDE instance, as long as they are exposed as a local port. See [Tidewave IDE's Remote Access](remote_access.md) to learn more

There are other exciting ways you can use spaces. Ask your coding agent for different ideas specific to your application and workflow.

## Status indicators

Spaces have three status indicators:

* Blue - the space is busy doing work
* Green - the space has completed the current task
* Yellow - the space is blocked on your input

You can see the status of each space on the sidebar. And the sidebar icon will reflect the color with highest priority:

<img src="assets/spaces-status.png" alt="Spaces, with different statuses" width="300px">
