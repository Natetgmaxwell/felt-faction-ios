import SwiftUI
import UIKit
import PhotosUI

/// The main session view. Tabs into buy-in / cashout / live
/// settlement (admin only). For v1 this is the "you are here"
/// screen during a session.
struct SessionMainView: View {
    let session: Session
    let member: Member
    @Environment(AppState.self) private var appState
    @State private var showingBuyIn = false
    @State private var showingCashout = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Image(systemName: "calendar")
                        Text(session.date.formatted(date: .abbreviated, time: .shortened))
                    }
                    if let location = session.location {
                        HStack {
                            Image(systemName: "mappin.and.ellipse")
                            Text(location)
                        }
                    }
                    if let theme = session.theme {
                        HStack {
                            Image(systemName: "sparkles")
                            Text(theme)
                        }
                    }
                    HStack {
                        Image(systemName: "creditcard")
                        Text("Working hand: \(member.currentWorkingHand ?? 0) CC")
                    }
                    if let phase = session.currentPhase {
                        HStack {
                            Image(systemName: "circle.dashed")
                            Text(phase == .phase1Casino ? "Phase I: Casino" : "Phase II: Social")
                                .foregroundStyle(.gold)
                        }
                    }
                } header: {
                    Text("Tonight")
                } footer: {
                    if appState.activeSession == nil {
                        Text("No active session. The House is patient.")
                    }
                }

                Section {
                    Button {
                        showingBuyIn = true
                    } label: {
                        Label("Buy In", systemImage: "arrow.up.circle.fill")
                    }
                    .disabled(session.status != .active && session.status != .planned)
                    Button {
                        showingCashout = true
                    } label: {
                        Label("Cash Out", systemImage: "arrow.down.circle.fill")
                    }
                    .disabled(session.status != .active)
                } header: {
                    Text("Actions")
                } footer: {
                    Text("Buy in adds to your working hand. Cash out at the end of the night — photo your stack and let the House count.")
                }

                // 2026-06-18 v10 refactor (commit 1 of the
                // page reorganization): LiveSettlementBoard moved
                // from here to Settings → Admin section. The
                // Session tab is becoming the Archive in a
                // follow-up refactor; the live settlement surface
                // consolidates in Settings where all admin
                // surfaces live. See
                // ideas/felt-faction-v10-improvements-2026-06-18.
                //
                // (the empty `if member.isAdminMember` block is
                //  intentionally kept to preserve the slot for the
                //  per-user buy-in view that lands in commit 2 —
                //  admins will see a per-RSVP buy-in list here,
                //  members will see a waitlist / no-op).
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(.black)
            .navigationTitle("Session")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .sheet(isPresented: $showingBuyIn) {
                NavigationStack {
                    BuyInView(member: member, session: session, appState: appState)
                }
            }
            .sheet(isPresented: $showingCashout) {
                NavigationStack {
                    CashoutView(member: member, session: session)
                }
            }
        }
        .tint(.gold)
    }
}
