//
//  AccountDetailViewController.swift
//  FinaTrack
//
//  Created by Wyclef Tavasi on 23/06/2025.
//

import UIKit

//This is a delegate protocol that notifies the HomeViewController when an account gets updated or deleted
protocol AccountDetailViewControllerDelegate: AnyObject {
    func didUpdateAccount()
    func didDeleteAccount()
}
class AccountDetailViewController: UIViewController {
    
    @IBOutlet weak var nameLabel: UILabel!
    @IBOutlet weak var balanceLabel: UILabel!
    
    //This holds the currently selected account, which is then referenced to the Home Page to send updates by the delegate
    var account: Account?
    weak var delegate: AccountDetailViewControllerDelegate?
    
    //This section ensures the user can always see the most recent information
    override func viewDidLoad() {
        super.viewDidLoad()
        updateUI()
    }
    
    func updateUI() {
        guard let account = account else { return }
        nameLabel.text = account.name
        balanceLabel.text = "Balance: Kshs \(account.balance)"
    }
    
    //When the button gets tapped the input is validated then the home page is refreshed after the account balance is updated
    @IBAction func depositTapped(_ sender: UIButton) {
        //It starts by showing an alert when the button is clicked. It prompts the user to input the amount to be deposited
        let alert = UIAlertController(title: "Deposit Money", message: "Enter the amount to deposit.", preferredStyle: .alert)
        alert.addTextField { textField in
            textField.placeholder = "Amount"
            textField.keyboardType = .decimalPad
        }
        
        //When the user taps the button, the block checks if the amount entered is valid and locates the account's position in the shared data folder for updating
        let depositAction = UIAlertAction(title: "Deposit", style: .default) { _ in
            if let amountText = alert.textFields?.first?.text,
               let amount = Double(amountText), amount > 0,
               let currentAccount = self.account,
               let index = AccountDataManager.shared.accounts.firstIndex(where: { $0.name == currentAccount.name && $0.balance == currentAccount.balance }) {
                
                //Performs the deposit then updates what the user sees
                AccountDataManager.shared.deposit(to: index, amount: amount)
                self.account = AccountDataManager.shared.accounts[index]
                self.updateUI()
                //Delegate is notified to refresh data on the Home Page
                self.delegate?.didUpdateAccount()
            } else {
                //Error which is shown if the input is invalid
                self.showAlert(message: "Please enter a valid amount.")
            }
        }
        //This adds actions to the alert and presents it
        alert.addAction(depositAction)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }
    
    //Handles the withdraw function when a user deposits funds
    @IBAction func withdrawTapped(_ sender: UIButton) {
        //The user is prompted to input the specific amount for withdrawal after clicking the button.
        let alert = UIAlertController(title: "Withdraw Money", message: "Enter the amount to withdraw.", preferredStyle: .alert)
        alert.addTextField { textField in
            textField.placeholder = "Amount"
            textField.keyboardType = .decimalPad
        }
        //Similar to the deposit button, this enables the action when the button is tapped
        let withdrawAction = UIAlertAction(title: "Withdraw", style: .default) { _ in
            if let amountText = alert.textFields?.first?.text,
               let amount = Double(amountText), amount > 0,
               let currentAccount = self.account,
               let index = AccountDataManager.shared.accounts.firstIndex(where: { $0.name == currentAccount.name && $0.balance == currentAccount.balance }) {
                
                if amount > self.account!.balance {
                    self.showAlert(message: "Insufficient funds.")
                    return
                }
                //Works similarly to the deposit section above where withdrawal is performed then the UI is updated
                AccountDataManager.shared.withdraw(from: index, amount: amount)
                self.account = AccountDataManager.shared.accounts[index]
                self.updateUI()
                self.delegate?.didUpdateAccount()
            } else {
                self.showAlert(message: "Please enter a valid amount.")
            }
        }
        alert.addAction(withdrawAction)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }
    
    //Handles the lock savings button once the button is tapped
    @IBAction func lockSavingsTapped(_ sender: UIButton) {
        showAlert(message: "Your savings have been locked for the set period.")
    }
    
    //Handles account deletion once the button is tapped
    @IBAction func deleteTapped(_ sender: UIButton) {
        //Start by confirming account validity
        guard let accountToDelete = account else { return }
        //Locate the account index in the shared data folder
        if let index = AccountDataManager.shared.accounts.firstIndex(where: { $0.name == accountToDelete.name && $0.balance == accountToDelete.balance }) {
            
            //Delete the account then notify the delegate
            AccountDataManager.shared.deleteAccount(at: index)
            delegate?.didDeleteAccount()
            
            //Then return to the home page
            navigationController?.popViewController(animated: true)
        
        }
    }
    //Utility function that shows simple alerts with a message
    private func showAlert(message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
