// Jarvis - MemoriesView.swift
// Everything Jarvis was asked to remember: add, edit, swipe to delete.

import SwiftUI

struct MemoriesView: View {
    @ObservedObject private var memory = MemoryStore.shared
    @State private var editing: MemoryItem?
    @State private var adding = false
    @State private var draft = ""

    var body: some View {
        List {
            if memory.items.isEmpty {
                Text("Nothing saved yet. Say “Jarvis, remember that…”")
                    .foregroundStyle(Theme.secondary)
                    .listRowBackground(Theme.card)
            }
            ForEach(memory.items.reversed()) { item in
                Button {
                    draft = item.text
                    editing = item
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.text)
                            .foregroundStyle(Theme.text)
                        Text(item.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(Theme.secondary)
                    }
                }
                .listRowBackground(Theme.card)
                .swipeActions {
                    Button(role: .destructive) {
                        memory.delete(item)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Memory")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    draft = ""
                    adding = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add memory")
            }
        }
        .alert("Remember", isPresented: $adding) {
            TextField("Something to remember", text: $draft)
            Button("Save") { _ = memory.add(draft) }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Edit memory", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Memory", text: $draft)
            Button("Save") {
                if let editing { memory.update(editing, text: draft) }
                editing = nil
            }
            Button("Cancel", role: .cancel) { editing = nil }
        }
    }
}
