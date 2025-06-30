//
//  AccountDataManager.swift
//  FinaTrack
//
//  Created by Wyclef Tavasi on 17/06/2025.
//

import Foundation


class AccountDataManager {
    static let shared = AccountDataManager()    
    private init() {}
    
    //Array that holds all sample account data in the specified format
    var accounts: [Account] = [
        Account(name: "M-Pesa", balance: 5000),
        Account(name: "Equity Bank", balance: 2800),
        Account(name: "KCB", balance: 20000),
        Account(name: "PayPal", balance: 1500)
    ]
 
    //Function created to allow funds to be deposited into specific account when selected on the home screen
    func deposit(to index: Int, amount: Double) {
        accounts[index].balance += amount
        accounts[index].transactions.append("Deposited: Kshs \(amount)")
    }

    //Function created to withdraw specified amount from the account
    func withdraw(from index: Int, amount: Double) {
        accounts[index].balance -= amount
        accounts[index].transactions.append("Withdrew: Kshs \(amount)")
    }

    //Function that deletes the account at the specified index
    func deleteAccount(at index: Int) {
        accounts.remove(at: index)
    }
}
