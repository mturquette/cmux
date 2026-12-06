// tmux sessions with their windows (BACKLOG 3 and 10, prototype).
// Each mirrored tmux session is a header row with its status line; its tmux windows are
// nested rows. One click on a window row selects that session's workspace and switches it
// to that window. Other workspaces are listed below the sessions.
// Copy to ~/.config/cmux/sidebars/tmux-sessions.swift and pick it from the sidebar menu.
//
// Written for the sidebar interpreter's subset: optionals are read with `if let` (it has no
// `!`), a button's action is a plain list of cmux(...) calls (it skips `if` there), and
// `.padding` takes one number (an edge set such as `.leading` is drawn as the default
// padding on every side).
ScrollView {
    VStack(alignment: .leading, spacing: 2) {
        ForEach(workspaces.filter { $0.tmux != nil }) { w in
            if let tmux = w.tmux {
                Button(action: { cmux("workspace.select", workspace_id: w.id) }) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Image(systemName: "rectangle.stack")
                                .font(.system(size: 10))
                                .foregroundColor(w.selected ? .primary : .secondary)
                            Text(tmux.session)
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                            Spacer()
                            if w.unread > 0 {
                                Text("\(w.unread)").font(.caption2).foregroundColor(.red)
                            }
                        }
                        if tmux.statusRuns.count > 0 {
                            HStack(spacing: 0) {
                                ForEach(tmux.statusRuns) { run in
                                    Text(run.text)
                                        .font(.system(size: 10, design: .monospaced))
                                        .bold(run.bold)
                                        .foregroundColor(run.fg ?? .secondary)
                                        .background(run.bg ?? "#00000000")
                                }
                            }
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .help("\(tmux.statusLeft)  \(tmux.statusRight)")
                        }
                    }
                    .padding(4)
                }
            }
            ForEach(w.tabs) { t in
                // workspace.select first, so a window whose tab id is not known yet still
                // brings its session forward.
                Button(action: {
                    cmux("workspace.select", workspace_id: w.id)
                    cmux("surface.focus", surface_id: t.surfaceId, workspace_id: w.id)
                }) {
                    HStack(spacing: 6) {
                        Rectangle()
                            .fill("#00000000")
                            .frame(width: 12, height: 14)
                        Rectangle()
                            .fill(w.selected && t.focused ? "#4C9EEB" : "#00000000")
                            .frame(width: 2, height: 14)
                        Text(t.title)
                            .font(.system(size: 12))
                            .lineLimit(1)
                            .foregroundColor(w.selected && t.focused ? .primary : .secondary)
                        Spacer()
                        if t.hasUnread {
                            Circle().fill("#4C9EEB").frame(width: 6, height: 6)
                        }
                    }
                    .padding(2)
                }
            }
        }
        Divider()
        ForEach(workspaces.filter { $0.tmux == nil }) { w in
            Button(action: { cmux("workspace.select", workspace_id: w.id) }) {
                HStack(spacing: 6) {
                    Rectangle()
                        .fill(w.selected ? "#4C9EEB" : "#00000000")
                        .frame(width: 2, height: 14)
                    Text(w.title)
                        .font(.system(size: 12))
                        .lineLimit(1)
                        .foregroundColor(w.selected ? .primary : .secondary)
                    Spacer()
                }
                .padding(4)
            }
        }
    }
}
