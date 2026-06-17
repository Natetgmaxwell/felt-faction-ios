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

                if member.isAdminMember {
                    Section {
                        NavigationLink {
                            LiveSettlementBoard(session: session)
                        } label: {
                            Label("Live Settlement Board", systemImage: "tv")
                        }
                    } header: {
                        Text("Admin")
                    }
                }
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
