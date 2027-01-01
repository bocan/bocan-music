import AppKit
import Foundation
import SwiftUI

extension SubsonicSongTable {
    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: SubsonicSongTableCoordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        coordinator.tableView?.delegate = nil
        coordinator.tableView?.dataSource = nil
        coordinator.tableView?.menu?.delegate = nil
        coordinator.dataSource?.coordinator = nil
        coordinator.dataSource = nil
        coordinator.tableView = nil
        coordinator.rows = []
        coordinator.rowIndexByID = [:]
        coordinator.applied = SubsonicSongTableUpdatePlan.Applied()
    }
}
