//
//  ProfileViewController.swift
//  FinaTrack
//
//  Created by Wyclef Tavasi on 17/06/2025.
//
import UIKit
//This is the view controller that manages all profile related details
class ProfileViewController: UIViewController {

    @IBOutlet weak var profilePicture: UIImageView!
    @IBOutlet weak var usernameLabel: UILabel!
    @IBOutlet weak var accountsCountLabel: UILabel!
    @IBOutlet weak var contactUsButton: UIButton!

    override func viewDidLoad() {
        super.viewDidLoad()
        setupProfile()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateAccountsCount()
    }

    func setupProfile() {
        usernameLabel.text = "Wyclef Tavasi"
    }

    func updateAccountsCount() {
        let count = AccountDataManager.shared.accounts.count
        accountsCountLabel.text = "\(count)"
    }

    @IBAction func contactUsTapped(_ sender: UIButton) {
        let alert = UIAlertController(title: "Contact Us", message: "You can reach us at:\nwtwasike@icloud.com", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
    @IBAction func logOutTapped(_ sender: UIButton) {
        let storyboard = UIStoryboard(name: "Main", bundle: nil)
        if let loginVC = storyboard.instantiateViewController(withIdentifier: "LoginViewController") as? LoginViewController {
            loginVC.modalPresentationStyle = .fullScreen
            present(loginVC, animated: true)
        }
    }
}
