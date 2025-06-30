//
//  HomeViewController.swift
//  FinaTrack
//
//  Created by Wyclef Tavasi on 16/06/2025.
//

import UIKit

class HomeViewController: UIViewController {
    @IBOutlet weak var welcomeLabel: UILabel!
    @IBOutlet weak var tableView: UITableView!
    @IBOutlet weak var totalBalanceLabel: UILabel!
    
    
    override func viewDidLoad() {
        super.viewDidLoad()
        welcomeLabel.text = "Welcome, Wyclef!"
        
        //These assign this specific view controller as the table view's delegate and data source
        tableView.delegate = self
        tableView.dataSource = self
        
        //Adds plus button to navbar
        navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .add, target: self, action: #selector(addAccountTapped))
        
        updateTotalBalance()
    }
    
    //Function that calculates and displays the balance of all available accounts
    func updateTotalBalance() {
        let total = AccountDataManager.shared.accounts.reduce(0) { $0 + $1.balance }
        totalBalanceLabel.text = "Total Balance: Kshs \(total)"
    }
    
    //Opens an alert to input a new account name and initial balance when the plus is tapped
    @objc func addAccountTapped() {
        let alert = UIAlertController(title: "Add New Account", message: "Enter account name and initial balance", preferredStyle: .alert)
        
        //Textfield for account name
        alert.addTextField { textField in
            textField.placeholder = "Account Name"
        }
        //Second textfield for accoount balance
        alert.addTextField { textField in
            textField.placeholder = "Initial Balance"
            textField.keyboardType = .decimalPad
        }
        //Action that then adds the new account
        let addAction = UIAlertAction(title: "Add", style: .default) { _ in
            guard let name = alert.textFields?[0].text, !name.isEmpty,
                  let balanceText = alert.textFields?[1].text, let balance = Double(balanceText) else {
                self.showAlert(message: "Please enter valid account details.")
                return
            }
            
            //Creates and adds the new account to the data manager
            let newAccount = Account(name: name, balance: balance)
            AccountDataManager.shared.accounts.append(newAccount)
            //The table view is then reloaded and updated
            self.tableView.reloadData()
            self.updateTotalBalance()
        }
        
        alert.addAction(addAction)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        present(alert, animated: true)
    }
}

extension HomeViewController: UITableViewDataSource, UITableViewDelegate {
    //Function that determines the number of accounts in the table view
    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        return AccountDataManager.shared.accounts.count
    }
    //Configures and returns a cell for each row in the table view
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        
        guard let cell = tableView.dequeueReusableCell(withIdentifier: "AccountCell", for: indexPath) as? AccountCell else {
            fatalError("Could not dequeue AccountCell")
        }
        //Gets the account and adds account data if any
        let account = AccountDataManager.shared.accounts[indexPath.row]
        cell.configure(with: account)
        
        return cell
    }
    //This function is triggered when a user taps on an account cell in the table view
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let storyboard = UIStoryboard(name: "Main", bundle: nil)
        if let detailVC = storyboard.instantiateViewController(withIdentifier: "AccountDetailViewController") as? AccountDetailViewController {
            detailVC.account = AccountDataManager.shared.accounts[indexPath.row]
            detailVC.delegate = self
            navigationController?.pushViewController(detailVC, animated: true)
        }
    }
    //Shows simple alert with message
    private func showAlert(message: String) {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
extension HomeViewController: AccountDetailViewControllerDelegate {
    //Called when an account is updated
    func didUpdateAccount() {
        tableView.reloadData()
        updateTotalBalance()
    }
    //Called when an account is deleted
    func didDeleteAccount() {
        tableView.reloadData()
        updateTotalBalance()
    }
}
