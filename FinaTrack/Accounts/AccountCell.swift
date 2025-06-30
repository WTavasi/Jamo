//
//  AccountCell.swift
//  FinaTrack
//
//  Created by Wyclef Tavasi on 16/06/2025.
//

import UIKit
class AccountCell: UITableViewCell{
    
    @IBOutlet weak var nameLabel: UILabel!
    @IBOutlet weak var balanceLabel: UILabel!
    

     //This function configures the cell with the account's data.
    func configure(with account: Account) {
        nameLabel.text = account.name
        balanceLabel.text = "Kshs \(account.balance)"
        
        //Styling the account table cells to be rounded with borders
        self.layer.cornerRadius = 12
        self.layer.masksToBounds = true
        self.layer.borderColor = UIColor.black.cgColor
        self.layer.borderWidth = 1.0
    }
}
