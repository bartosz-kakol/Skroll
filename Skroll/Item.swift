//
//  Item.swift
//  Skroll
//
//  Created by Bartosz Kąkol on 03/12/2026.
//

import Foundation
import SwiftData

@Model
final class Item {
    var timestamp: Date
    
    init(timestamp: Date) {
        self.timestamp = timestamp
    }
}
