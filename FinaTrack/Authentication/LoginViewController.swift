//
//  ViewController.swift
//  FinaTrack
//
//  Created by Wyclef Tavasi on 12/06/2025.
//

import UIKit

class LoginViewController: UIViewController {
    @IBOutlet weak var emailTextField: UITextField!
    @IBOutlet weak var passwordTextField: UITextField!
    
    override func viewDidLoad() {
        super.viewDidLoad()
        
    }
    
    @IBAction func loginTapped(_ sender: UIButton) {
        let email = emailTextField.text ?? ""
        let password = passwordTextField.text ?? ""
        
        if email.isEmpty || password.isEmpty {
            showAlert("Please enter your details.")
            return
        }
        if email == "wtwasike@gmail.com" && password == "PASSword!" {
            print("Login successful!")
            
            //This section ensures that once the user logs in, the system navigates to the home screen and sets it as a root view controller
            if let tabBarVC = storyboard?.instantiateViewController(withIdentifier: "MainTabBarController"),
            let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
            let sceneDelegate = windowScene.delegate as? SceneDelegate {

                sceneDelegate.window?.rootViewController = tabBarVC
                sceneDelegate.window?.makeKeyAndVisible()
            }
            
        } else {
            showAlert("User details not found in records. Please sign up!")
        }
    }

    @IBAction func goToSignUp(_ sender: UIButton) {
        performSegue(withIdentifier: "toSignUp", sender: self)
    }
    //I created this function to make an alert pop up when necessary e.g. when the user inputs their details in the wrong way
    private func showAlert(_ message: String){
        let alert = UIAlertController(title: "Login error detected.", message: message, preferredStyle: .alert)
        //This adds an "OK" button which the user can tap to dismiss the alert
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        //This presents the alert to the user
        present(alert, animated: true)
    }
}

